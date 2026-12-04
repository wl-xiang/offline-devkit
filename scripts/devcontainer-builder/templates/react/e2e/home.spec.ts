import { expect, test } from "@playwright/test";

test("home page renders the React stack title", async ({ page }) => {
  await page.goto("/");
  await expect(
    page.getByRole("heading", { name: /React 19 \+ TypeScript \+ Vite Plus/ }),
  ).toBeVisible();
});
