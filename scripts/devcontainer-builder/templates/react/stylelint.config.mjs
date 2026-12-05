export default {
  extends: ["stylelint-config-standard"],
  ignoreFiles: ["dist/**", "node_modules/**"],
  rules: {
    // Tailwind CSS v4 使用 @import "tailwindcss"（不需要 url()）
    "import-notation": null,
  },
};
