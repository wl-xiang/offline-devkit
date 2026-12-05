import { Link, Outlet } from "react-router";

export default function App() {
  return (
    <div className="min-h-screen bg-slate-950 text-slate-100">
      <header className="border-b border-slate-800">
        <div className="mx-auto flex max-w-5xl items-center justify-between px-6 py-4">
          <span className="font-semibold tracking-wide">React 19 + Vite Plus</span>
          <nav className="flex gap-4 text-sm text-slate-300">
            <Link className="hover:text-sky-400" to="/">
              Home
            </Link>
            <Link className="hover:text-sky-400" to="/about">
              About
            </Link>
          </nav>
        </div>
      </header>
      <Outlet />
    </div>
  );
}
