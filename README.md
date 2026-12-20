# PATA

PATA is a Tanzania-first marketplace and quest rewards platform. Users discover products, local businesses and limited reward quests. Initial MVP uses demo content; real accounts, payouts and verification must be connected and secured before launch.

## Stack
- Next.js App Router + TypeScript
- Supabase (Postgres, Auth, Storage)
- Vercel deployment

## Local setup
1. Install Node.js 20+
2. Run `npm install`
3. Copy `.env.example` to `.env.local` and fill in Supabase URL and anon key
4. Run `npm run dev`

## Safety
The initial interface is a prototype. Do not represent demo claims as real reservations or rewards. Reward issuance and payouts must be server-side, idempotent, audited and funded before production.