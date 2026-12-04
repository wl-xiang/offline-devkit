import { createBrowserRouter } from "react-router";
import { Layout } from "@/components/layout";
import { AboutPage } from "@/pages/about";
import { HomePage } from "@/pages/home";

// React Router v7 数据路由；需要端到端类型安全时可替换为 TanStack Router。
export const router = createBrowserRouter([
  {
    path: "/",
    element: <Layout />,
    children: [
      { index: true, element: <HomePage /> },
      { path: "about", element: <AboutPage /> },
    ],
  },
]);
