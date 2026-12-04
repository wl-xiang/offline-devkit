import { zodResolver } from "@hookform/resolvers/zod";
import { useForm } from "react-hook-form";
import { z } from "zod";
import { Button } from "@/components/ui/button";
import { Field, FieldError, FieldLabel } from "@/components/ui/field";
import { Input } from "@/components/ui/input";

const schema = z.object({
  name: z.string().min(2, "至少输入 2 个字符"),
});

type FormValues = z.infer<typeof schema>;

export function AboutPage() {
  const {
    register,
    handleSubmit,
    formState: { errors, isSubmitSuccessful },
  } = useForm<FormValues>({ resolver: zodResolver(schema) });

  return (
    <main className="mx-auto max-w-xl px-6 py-12">
      <h1 className="text-2xl font-semibold">表单示例</h1>
      <p className="mt-2 text-slate-400">react-hook-form + zod + shadcn/ui Nova Field。</p>
      <form className="mt-8 space-y-4" onSubmit={handleSubmit(() => undefined)}>
        <Field data-invalid={!!errors.name}>
          <FieldLabel htmlFor="name">名称</FieldLabel>
          <Input id="name" {...register("name")} aria-invalid={!!errors.name} />
          <FieldError errors={[errors.name]} />
        </Field>
        <Button type="submit">提交</Button>
        {isSubmitSuccessful && <p role="status">校验通过</p>}
      </form>
    </main>
  );
}
