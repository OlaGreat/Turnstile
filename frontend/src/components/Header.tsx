"use client";

import { ConnectButton } from "@rainbow-me/rainbowkit";

export function Header() {
  return (
    <header className="flex items-center justify-between border-b border-neutral-800 px-6 py-4">
      <div>
        <h1 className="text-lg font-semibold tracking-tight">Turnstile</h1>
        <p className="text-xs text-neutral-500">am-AMM manager auction · rent-velocity throttle · Sepolia</p>
      </div>
      <ConnectButton />
    </header>
  );
}
