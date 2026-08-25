import { Header } from "@/components/Header";
import { AuctionDashboard } from "@/components/AuctionDashboard";
import { BidPanel } from "@/components/BidPanel";
import { AttackSimulator } from "@/components/AttackSimulator";
import { MAIN_DEPLOYMENT } from "@/lib/contracts";

export default function Home() {
  return (
    <div className="flex flex-1 flex-col">
      <Header />
      <main className="mx-auto flex w-full max-w-4xl flex-1 flex-col gap-10 px-6 py-8">
        <section className="grid gap-6 lg:grid-cols-[2fr_1fr]">
          <AuctionDashboard deployment={MAIN_DEPLOYMENT} />
          <BidPanel deployment={MAIN_DEPLOYMENT} />
        </section>

        <hr className="border-neutral-800" />

        <AttackSimulator />
      </main>
    </div>
  );
}
