import type { NextConfig } from "next";

const nextConfig: NextConfig = {
  // RainbowKit's default connector set pulls in wagmi's Coinbase "baseAccount" connector, which
  // pulls in @coinbase/cdp-sdk. That SDK dynamically imports optional x402 payment-scheme
  // packages (@x402/evm/upto/client etc.) we never install and never use — we only use basic
  // wallet connection, not Coinbase's payment features. Next's server bundler tries to statically
  // resolve those dynamic imports at build time and fails since they're genuinely not installed.
  // Marking these external opts them out of bundling in favor of native `require` at runtime,
  // which only actually executes if that unused code path runs.
  serverExternalPackages: ["@coinbase/cdp-sdk", "@base-org/account"],
};

export default nextConfig;
