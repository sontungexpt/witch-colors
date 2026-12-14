export function Demo() {
  const c = "#22c55e";
  const bg = "rgba(15, 23, 42, 0.8)";
  return (
    <div
      style={{ color: "#f97316", backgroundColor: "hsl(210 40% 96%)" }}
      className="bg-slate-900 text-emerald-400 border-sky-500 ring-offset-slate-900"
    >
      <span>{c}</span>
      <span>{bg}</span>
      <span className="hover:bg-red-700 text-white">tailwind</span>
    </div>
  );
}
