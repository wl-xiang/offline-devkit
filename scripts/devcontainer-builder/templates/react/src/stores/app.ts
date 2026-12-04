import { create } from "zustand";
import { devtools, persist } from "zustand/middleware";
import { immer } from "zustand/middleware/immer";

interface AppState {
  count: number;
  theme: "light" | "dark";
  increment: () => void;
  toggleTheme: () => void;
}

// UI 状态与面板偏好由 Zustand 管理；服务端数据交给 TanStack Query。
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
      { name: "react-app-preferences" },
    ),
  ),
);
