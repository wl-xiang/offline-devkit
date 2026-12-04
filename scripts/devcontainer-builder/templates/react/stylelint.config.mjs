export default {
  extends: ["stylelint-config-standard", "stylelint-config-tailwindcss"],
  ignoreFiles: ["dist/**", "node_modules/**", ".pnpm-store/**"],
  rules: {
    // Tailwind CSS v4 的 @import "tailwindcss" / @theme / @apply 由 Tailwind 处理。
    "import-notation": null,
    "at-rule-no-unknown": null,
    "at-rule-prelude-no-invalid": null,
    // shadcn/ui Nova 官方主题使用 oklch(0.145 0 0) 形式，不强制百分比/deg。
    "lightness-notation": null,
    "hue-degree-notation": null,
    // Oxfmt 与 Nova 官方 CSS 不在 @layer base 的连续规则之间插入空行。
    "rule-empty-line-before": null,
  },
};
