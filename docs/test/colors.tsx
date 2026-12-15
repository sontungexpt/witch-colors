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

export const newSpaces = {
  hwb: "hwb(200 10% 20%)",
  lab: "lab(62.5% 40 -30)",
  lch: "lch(60% 50 120 / 50%)",
  oklab: "oklab(0.7 0.1 -0.1)",
  oklch: "oklch(62.8% 0.2577 29.23)",
  hsluv: "hsluv(12.177 100% 53.237%)",
};
