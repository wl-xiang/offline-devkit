from __future__ import annotations

import pathlib
import sys
import unittest

SCRIPT_DIR = pathlib.Path(__file__).resolve().parent.parent
REPO_ROOT = SCRIPT_DIR.parent.parent
sys.path.insert(0, str(SCRIPT_DIR))

from lib import params, upstream, util  # noqa: E402


class BuilderUnitTests(unittest.TestCase):
    def base_env(self):
        return {
            "INPUT_XXLJOB_VERSION": "v3.5.0",
            "INPUT_GITEA_ENDPOINT": "https://gitea.internal.example.com/gitea/",
            "INPUT_GITEA_TOKEN": "secret-gitea-token-xyz",
            "INPUT_XXLJOB_ADMIN_TOKEN": "my_xxl_token",
        }

    def test_workflow_inputs_synced_and_under_limit(self):
        self.assertLessEqual(len(params.WORKFLOW_INPUTS), 25)
        yml = (REPO_ROOT / ".github" / "workflows" / "build-xxl-job-executor.yml")
        if yml.exists():
            import re
            text = yml.read_text(encoding="utf-8")
            self.assertIn("name: Build XXL job executor", text)
            for key in params.WORKFLOW_INPUTS:
                self.assertIsNotNone(re.search(rf"^      {re.escape(key)}:\s*$", text, re.M), key)
                self.assertIn(f"INPUT_{key.upper()}: ${{{{ inputs.{key} }}}}", text)
            # Also confirm no unexpected workflow_dispatch inputs were added without updating WORKFLOW_INPUTS.
            block = text.split("  workflow_dispatch:\n    inputs:\n", 1)[1].split("\nconcurrency:", 1)[0]
            found = re.findall(r"^      ([a-z0-9_]+):\s*$", block, flags=re.M)
            self.assertEqual(set(found), set(params.WORKFLOW_INPUTS))

    def test_docker_run_env_file_is_raw_unquoted(self):
        import tempfile
        from lib import e2e
        with tempfile.TemporaryDirectory() as td:
            p = pathlib.Path(td) / "admin.env"
            url = "jdbc:mysql://127.0.0.1:3306/xxl_job?a=1&b=2"
            e2e.write_docker_run_env_file(p, {"SPRING_DATASOURCE_URL": url, "PWD": 'pa$$"word'})
            text = p.read_text(encoding="utf-8")
            self.assertIn(f"SPRING_DATASOURCE_URL={url}\n", text)
            self.assertIn('PWD=pa$$"word\n', text)
            self.assertNotIn(f'="{url}"', text)
            with self.assertRaises(ValueError):
                e2e.write_docker_run_env_file(p, {"BAD": "a\nb"})

    def test_env_token_fallback_and_normalization(self):
        env = self.base_env()
        env["INPUT_GITEA_TOKEN"] = ""
        env["SECRET_GITEA_TOKEN"] = "from-secret"
        env["INPUT_XXLJOB_ADMIN_TOKEN"] = ""
        cfg = params.load_from_env(env)
        self.assertEqual(cfg["gitea_token"], "from-secret")
        self.assertEqual(cfg["gitea_endpoint"], "https://gitea.internal.example.com/gitea")
        self.assertEqual(cfg["xxljob_admin_token"], "default_token")
        self.assertTrue(cfg["warnings"])
        self.assertNotIn("from-secret", str(cfg["redacted_inputs"]))

    def test_pip_apt_injection_rejected(self):
        env = self.base_env()
        env["INPUT_PIP_PACKAGES"] = "requests $ --upgrade pip"
        with self.assertRaises(params.InputError):
            params.load_from_env(env)
        env = self.base_env()
        env["INPUT_APT_PACKAGES"] = "curl; rm -rf /"
        with self.assertRaises(params.InputError):
            params.load_from_env(env)
        env = self.base_env()
        env["INPUT_PIP_PACKAGES"] = "requests==2.32.3\npandas==2.2.3$pydantic"
        cfg = params.load_from_env(env)
        self.assertEqual(cfg["pip_packages"], ["requests==2.32.3", "pandas==2.2.3", "pydantic"])

    def test_appname_and_token_whitespace_rules(self):
        env = self.base_env()
        env["INPUT_XXLJOB_EXECUTOR_APPNAME"] = "Bad_Name"
        with self.assertRaises(params.InputError):
            params.load_from_env(env)
        env = self.base_env()
        env["INPUT_XXLJOB_ADMIN_TOKEN"] = "UpperCaseWithDash-OK-db-ok"
        cfg = params.load_from_env(env)
        self.assertEqual(cfg["xxljob_admin_token"], "UpperCaseWithDash-OK-db-ok")
        self.assertTrue(any("网页表单默认规则" in w for w in cfg["warnings"]))

    def test_dotenv_quote(self):
        self.assertEqual(util.dotenv_quote("a$b'c\"d\\"), '"a$$b\'c\\"d\\\\"')
        with self.assertRaises(ValueError):
            util.dotenv_quote("bad\nline")

    def test_pom_template_renders_all_placeholders(self):
        tpl = (SCRIPT_DIR / "src-template" / "pom.xml.template").read_text(encoding="utf-8")
        vals = {
            "__JAVA_VERSION__": "17",
            "__SPRING_BOOT_VERSION__": "4.1.1",
            "__XXLJOB_VERSION__": "3.5.0",
            "__NETTY_VERSION__": "4.2.19.Final",
            "__GSON_VERSION__": "2.14.0",
            "__GROOVY_VERSION__": "6.0.0",
        }
        for k, v in vals.items():
            self.assertIn(k, tpl)
            tpl = tpl.replace(k, v)
        self.assertNotIn("__SPRING_BOOT_VERSION__", tpl)
        import xml.etree.ElementTree as ET
        root = ET.fromstring(tpl)
        ns = {"p": "http://maven.apache.org/POM/4.0.0"}
        self.assertEqual(root.find("p:artifactId", ns).text, "xxl-job-executor-python")

    def test_maven_settings_mirror(self):
        s = upstream.render_maven_settings("https://maven.example.com/repository/maven-public")
        self.assertIn("https://maven.example.com/repository/maven-public", s)
        self.assertIn("<mirrorOf>central</mirrorOf>", s)
        empty = upstream.render_maven_settings("")
        self.assertNotIn("__MAVEN_MIRRORS__", empty)
        self.assertNotIn("<mirrors>", empty)


if __name__ == "__main__":
    unittest.main()
