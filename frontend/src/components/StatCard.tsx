export function StatCard({
  label,
  value,
  sub,
}: {
  label: string;
  value: string;
  sub?: string;
}) {
  return (
    <div className="min-w-0 rounded-lg border border-neutral-800 bg-neutral-900/50 p-4">
      <div className="truncate text-xs uppercase tracking-wide text-neutral-500">{label}</div>
      <div className="mt-1 truncate text-xl font-semibold text-neutral-100" title={value}>
        {value}
      </div>
      {sub && (
        <div className="mt-0.5 truncate text-xs text-neutral-500" title={sub}>
          {sub}
        </div>
      )}
    </div>
  );
}
