import { useQuery } from "@tanstack/react-query";
import { Sparkles } from "lucide-react";
import { motion } from "motion/react";
import { useState } from "react";
import { Button } from "@/components/ui/button";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogHeader,
  DialogTitle,
  DialogTrigger,
} from "@/components/ui/dialog";
import { useAppStore } from "@/stores/app";

export function HomePage() {
  const count = useAppStore((state) => state.count);
  const theme = useAppStore((state) => state.theme);
  const increment = useAppStore((state) => state.increment);
  const toggleTheme = useAppStore((state) => state.toggleTheme);
  const [dialogOpen, setDialogOpen] = useState(false);
  const { data: queryStatus } = useQuery({
    queryKey: ["stack-status"],
    queryFn: async () => "TanStack Query ready",
    staleTime: Number.POSITIVE_INFINITY,
  });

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
          React Router、Zustand、TanStack Query、Tailwind CSS v4、shadcn/ui Nova + Base UI 已预装。
        </p>
        <p className="mt-2 text-sm text-slate-500">{queryStatus}</p>
        <div className="mt-6 flex flex-wrap items-center gap-3">
          <Button onClick={increment}>计数 {count}</Button>
          <Button variant="outline" onClick={toggleTheme}>
            主题 {theme}
          </Button>
          <Dialog open={dialogOpen} onOpenChange={setDialogOpen}>
            <DialogTrigger render={<Button variant="ghost" />}>打开对话框</DialogTrigger>
            <DialogContent>
              <DialogHeader>
                <DialogTitle>shadcn/ui Nova</DialogTitle>
                <DialogDescription>该组件由 Base UI 驱动，未混用 Radix。</DialogDescription>
              </DialogHeader>
              <Button onClick={() => setDialogOpen(false)}>知道了</Button>
            </DialogContent>
          </Dialog>
        </div>
      </motion.section>
    </main>
  );
}
