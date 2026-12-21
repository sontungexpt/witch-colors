export function Demo() {
  return (
    <div className="p-4 space-y-2">
      {/* EXPECT: built-in Tailwind colors resolve */}
      <div className="bg-red-500 text-sky-300 border-zinc-900">built-in</div>

      {/* EXPECT: v4 @theme colors resolve (when this project loads docs/test/colors-tailwind.css) */}
      <div className="bg-mint-500 text-brand border-card">v4 @theme</div>

      {/* EXPECT: lime should NOT resolve if v4 @theme reset is active (lime-* initial) */}
      <div className="bg-lime-500 text-lime-400">lime reset check</div>

      {/* EXPECT: gradient/ring utilities resolve */}
      <div className="from-indigo-500 via-purple-500 to-pink-500">gradient</div>
      <button className="ring-offset-emerald-200 ring-cyan-400">ring</button>

      {/* EXPECT: v3 tailwind.config.json colors resolve (brandjson/panel-*) */}
      <div className="bg-brandjson text-panel-light border-panel">v3 config.json</div>

      {/* EXPECT: NOT resolve (invalid/non-color tokens) */}
      <div className="bg-not-a-color text-foo-500">invalid</div>
    </div>
  )
}
