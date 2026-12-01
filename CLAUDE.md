# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Architecture decisions

Target design and task list: see `PLAN.md`.

- Remove the Express backend; the frontend talks to Supabase directly via supabase-js.
- Supabase Auth with Google sign-in only, restricted to @bmsce.ac.in, enforced in database RLS policies.
- Row Level Security: users read/write only their own rows and storage folder.
- Certificates live in a private storage bucket, viewed via signed URLs (no Google Docs viewer).
- Points come from a rules config in `frontend/src/rules/`; activity types are fixed, per-unit, assessed.
- Caps: 20 per activity and per category, whole degree; each fest (PHASESHIFT, UTSAV) has its own 20 cap; Publications and Patents have separate 20 caps; report submission gives 0 points.
- Same work at multiple stages (submitted -> published, filed -> granted): only the highest stage counts; the later entry links to the earlier one.
- Counted vs excess points are computed from all entries ordered by event date, never stored.
- Open rule questions (60 college / 40 NGO grouping, project "winner", DPC points, seminars vs value-added courses, sponsorship rounding) are pending with the Dean; do not guess them in code.
- Existing Supabase data may be deleted.
- Hosting: Vercel (frontend) + Supabase free tier.

## Overview

Actitracker: students upload activity certificates (PDF/JPG/PNG) with title, points and event date, and track total points. A single npm project in `frontend/` (Vite + React 19, ESM). There is no backend; the frontend talks to Supabase directly.

## Commands

All from `frontend/`:
- `npm install`, `npm run dev` (Vite), `npm run build`, `npm run preview`
- `npm run lint` (ESLint), `npm test` (Vitest, `vitest run`)

Environment: `frontend/.env` with `VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY` (see `frontend/.env.example`).

Database: the schema lives in `supabase/migrations/` and is applied manually in the Supabase SQL editor.

## Architecture

- `src/lib/supabaseClient.js` creates the supabase-js client (throws if the env vars are missing). `src/lib/entriesApi.js` holds `listEntries`, `createEntry` (upload then insert, with cleanup on failure), `deleteEntry` and `getViewUrl` (signed URL). `src/lib/auth.js` only exports `isCollegeEmail` (the @bmsce.ac.in check); Google sign-in and sign-out are in `AuthGate.jsx`. `src/lib/filePath.js` builds `<user_id>/<uuid>-<name>` storage paths.
- `src/components/`: `AuthGate.jsx` (sign-in gate), `UploadForm.jsx` (free-text name, points and date; categories not wired yet, `entriesApi` uses an `uncategorized` placeholder), `CertificateList.jsx`, `RadialGauge.jsx`. `App.jsx` loads entries, sums points on the client and hardcodes the target of 100 (until the rules engine lands).
- Entries live in the `entries` table; files live in the private `entry-files` bucket and are viewed via signed URLs.

## Gotchas

- Numeric columns from Supabase can arrive as strings; wrap them in `Number()` before doing arithmetic.
- Never put the `service_role` key in the frontend. Only the anon key is used, and RLS does the enforcement.
- Storage paths must be `<user_id>/<file>`; the storage RLS policies match on the first folder.
- Account deletion requests: deleting the auth user cascades entries rows but NOT storage files — also delete the user's folder `<user_id>/` in the `entry-files` bucket.
- `.github/workflows/keep-alive.yml` pings every 3 days via the RPC `public.keep_alive()`, NOT a table, because anon has no table privileges. It needs repo secrets `SUPABASE_URL` and `SUPABASE_ANON_KEY`.
- Migrations, including `003_keep_alive_rpc.sql`, are applied by hand in the Supabase SQL editor.
- Scheduled workflows only run from `main`, and GitHub disables them after 60 days of repo inactivity.

## Conventions (must follow)

- Rules are data in `frontend/src/rules/rulesData.js`; calculation logic lives only in `frontend/src/rules/engine.js` as pure functions with tests. UI never hardcodes points or caps.
- `docs/RULES.md` is the source of truth; if code and RULES.md disagree, stop and ask.
- Rule/category/activity/criteria IDs are permanent (stored in DB). Never rename or delete; mark retired instead.
- All Supabase calls live in `frontend/src/lib/*Api.js`. Components never import the supabase client directly (`AuthGate` is the one allowed exception, for auth).
- Counted/excess points are computed by the engine, never stored.
- No new dependencies without stating why.
- Commit messages use Conventional Commits: type(scope): summary (Tx.y). Types: feat, fix, refactor, test, docs, chore.
