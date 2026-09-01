"use client";

import { ConnectButton } from "@rainbow-me/rainbowkit";

export function Header() {
  return (
    <header className="flex flex-wrap items-center justify-between gap-3 border-b border-neutral-800 px-6 py-4">
      <div className="min-w-0">
        <h1 className="text-lg font-semibold tracking-tight">Turnstile</h1>
        <p className="truncate text-xs text-neutral-500">am-AMM manager auction · rent-velocity throttle · Sepolia</p>
      </div>
      <ConnectButton />
    </header>
  );
}
