import { getDefaultConfig } from "@rainbow-me/rainbowkit";
import { http } from "wagmi";
import { sepolia } from "wagmi/chains";

// WalletConnect project ID is optional for local dev (RainbowKit falls back to injected-only
// connectors without it) — set NEXT_PUBLIC_WALLETCONNECT_PROJECT_ID for the deployed demo so
// mobile wallet QR-code connect works too.
export const wagmiConfig = getDefaultConfig({
  appName: "Turnstile",
  projectId: process.env.NEXT_PUBLIC_WALLETCONNECT_PROJECT_ID || "turnstile-dev-placeholder",
  chains: [sepolia],
  transports: {
    // falls back to wagmi's default public Sepolia RPC if unset
    [sepolia.id]: http(process.env.NEXT_PUBLIC_SEPOLIA_RPC_URL),
  },
  ssr: true,
});
