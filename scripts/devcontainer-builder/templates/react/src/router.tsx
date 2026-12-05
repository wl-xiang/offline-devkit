import { createBrowserRouter } from "react-router";
import App from "@/App";
import About from "@/pages/About";
import Home from "@/pages/Home";

export const router = createBrowserRouter([
  {
    path: "/",
    element: <App />,
    children: [
      { index: true, element: <Home /> },
      { path: "about", element: <About /> },
    ],
  },
]);
