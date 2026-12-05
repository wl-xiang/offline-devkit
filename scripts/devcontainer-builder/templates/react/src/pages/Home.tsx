import { Sparkles } from "lucide-react";
import { motion } from "motion/react";
import { Button } from "@/components/ui/button";
import { useAppStore } from "@/stores/app";

export default function Home() {
  const count = useAppStore((state) => state.count);
  const theme = useAppStore((state) => state.theme);
  const increment = useAppStore((state) => state.increment);
  const toggleTheme = useAppStore((state) => state.toggleTheme);

  return (
    <main className="mx-auto flex min-h-[calc(100vh-65px)] max-w-5xl items-center justify-center px-6 py-12">
      <motion.section
        initial={{ opacity: 0, y: 12 }}
        animate={{ opacity: 1, y: 0 }}
        className="w-full max-w-xl rounded-2xl border border-slate-800 bg-slate-900/70 p-8 shadow-xl"
      >
        <h1 className="flex items-center gap-2 text-2xl font-semibold">
          <Sparkles className="h-6 w-6 text-sky-400" />
          React 19 + TypeScript + Vite Plus
        </h1>
        <p className="mt-3 text-slate-400">
          shadcn/ui（nova + Base UI）、React Router、Zustand、TanStack Query、Tailwind CSS v4、
          dnd-kit、TipTap 已预装。
        </p>
        <div className="mt-6 flex items-center gap-3">
          <Button onClick={increment}>计数 {count}</Button>
          <Button variant="outline" onClick={toggleTheme}>
            主题 {theme}
          </Button>
        </div>
      </motion.section>
    </main>
  );
}
