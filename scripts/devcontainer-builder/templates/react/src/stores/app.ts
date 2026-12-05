import { create } from "zustand";
import { devtools, persist } from "zustand/middleware";
import { immer } from "zustand/middleware/immer";

type Theme = "light" | "dark";

type AppState = {
  count: number;
  theme: Theme;
  increment: () => void;
  toggleTheme: () => void;
};

// 客户端状态用 Zustand（persist 持久化 + immer 可变写法 + devtools）；
// 服务端数据交给 TanStack Query，二者分层使用。
export const useAppStore = create<AppState>()(
  devtools(
    persist(
      immer((set) => ({
        count: 0,
        theme: "dark",
        increment: () =>
          set((state) => {
            state.count += 1;
          }),
        toggleTheme: () =>
          set((state) => {
            state.theme = state.theme === "dark" ? "light" : "dark";
          }),
      })),
      { name: "app-store" },
    ),
    { name: "AppStore" },
  ),
);
