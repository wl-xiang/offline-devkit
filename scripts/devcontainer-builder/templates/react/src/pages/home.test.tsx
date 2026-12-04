import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { fireEvent, render, screen } from "@testing-library/react";
import { MemoryRouter } from "react-router";
import { describe, expect, it } from "vite-plus/test";
import { HomePage } from "@/pages/home";

describe("HomePage", () => {
  it("renders the stack title and increments the persisted store", () => {
    const queryClient = new QueryClient();
    render(
      <QueryClientProvider client={queryClient}>
        <MemoryRouter>
          <HomePage />
        </MemoryRouter>
      </QueryClientProvider>,
    );

    expect(screen.getByRole("heading", { name: /React 19/ })).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: /计数/ }));
    expect(screen.getByRole("button", { name: "计数 1" })).toBeInTheDocument();
  });
});
