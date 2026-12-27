# ActiTracker

ActiTracker helps BMSCE students track their AICTE activity points. You sign in with your college Google account, upload certificates, and the app works out how many points count after the caps in the college guidelines.

**Live:** https://actitracker.vercel.app

## Key features

- Google sign-in for `@bmsce.ac.in` accounts. Other Google accounts can still create an auth user, but row-level security gives them no data.
- Add an entry by choosing Category → Activity → Criteria. Points come from the rules, not from what you type (except "assessed" activities, where you enter the points on your certificate up to a maximum).
- Certificate upload (PDF, JPG or PNG, up to 2 MB). Images are compressed in the browser first. Files are private and open through short-lived links.
- Dashboard with progress against your target (100 for regular entry, 75 for lateral entry), per-category progress, and points that are over a cap shown separately as "excess".
- Per-academic-year view with a warning when a year is below 30 points.
- Edit an entry's name and date, or delete it (the totals are recalculated).
- Entries that upgrade an earlier one (paper submitted → published, patent filed → granted, qualifying exam appeared → qualified or ranked) count only at the highest stage.

## Tech stack

| Technology | Role |
|---|---|
| React 19 + Vite 8 | Single-page web app, built to static files |
| Supabase (Postgres, Auth, Storage) | Database, Google sign-in, private certificate storage |
| `@supabase/supabase-js` | The browser talks to Supabase directly (no custom backend) |
| Vitest 5 | Unit tests (mostly the points engine) |
| ESLint 9 | Linting |
| GitHub Actions | CI: lint, test, build |
| Vercel | Hosting, auto-deploys from `main` |

## Quick start

```bash
git clone https://github.com/jaykrtech/Actitracker.git
cd Actitracker/frontend
npm ci
cp .env.example .env     # then edit .env
npm run dev
```

`frontend/.env` needs two variables (placeholders shown in `.env.example`):

| Variable | Meaning |
|---|---|
| `VITE_SUPABASE_URL` | Your Supabase project URL |
| `VITE_SUPABASE_ANON_KEY` | Your Supabase anon (public) key |

The app throws at start-up if either is missing. To run it against your own Supabase project, follow [Setup](#setup).

## Setup

### Node

Use Node 22.12 or later in the 22 line, or Node 24 (CI uses 24).

### Database

In the Supabase SQL editor, run these files from `supabase/migrations/` one at a time, in this order:

1. `001_entries_auth_rls.sql`
2. `002_entries_update_columns.sql`
3. `003_keep_alive_rpc.sql`
4. `004_entries_grants.sql`
5. `005_roster_roles.sql`
6. `006_rules.sql`
7. `007_submissions.sql`
8. `008_points.sql`
9. `009_access.sql`
10. `010_storage.sql`
11. `011_decisions.sql`
12. `012_year_locks.sql`

Verification queries are in the comments at the end of 001_entries_auth_rls.sql and 002_entries_update_columns.sql.

003 has no verification query; check it by running the keep-alive workflow (below).

To test the migrations in a throwaway local database (needs Docker and Node), run `bash supabase/tests/run.sh` from the repository root.

### Google sign-in

- [ ] In Google Cloud, configure the OAuth consent screen (`openid`, `email`, `profile` scopes) and publish it.
- [ ] Create an OAuth client of type "Web application".
- [ ] Add authorised JavaScript origins: `http://localhost:5173` and your production URL.
- [ ] Add the authorised redirect URI shown on Supabase's Google provider page (`https://<project-ref>.supabase.co/auth/v1/callback`).
- [ ] In Supabase Authentication, enable the Google provider with the client ID and secret.
- [ ] In Supabase URL configuration, set the Site URL to your production URL, and add `http://localhost:5173` and the production URL to the Redirect URLs.

### Keep-alive workflow

Add the repository secrets `SUPABASE_URL` and `SUPABASE_ANON_KEY` (GitHub: Settings → Secrets and variables → Actions). Then run "Supabase keep-alive" from the Actions tab; the log should show `HTTP status: 200`.

## Scripts

Run from `frontend/`.

| Command | What it does |
|---|---|
| `npm run dev` | Start the Vite dev server |
| `npm run lint` | Run ESLint |
| `npm test` | Run the Vitest tests once |
| `npm run build` | Build to `frontend/dist/` |
| `npm run preview` | Serve the built app locally |

To run one test file:

```bash
npm test -- src/rules/engine.test.js
```

## Project structure

| Path | Contents |
|---|---|
| `frontend/` | The whole app (Vite + React) |
| `frontend/src/components/` | React components (sign-in gate, upload form, list, gauge, profile) |
| `frontend/src/lib/` | All Supabase calls (`*Api.js`) and small helpers |
| `frontend/src/rules/` | Rules data, the points engine, and their tests |
| `frontend/src/points/` | The version 2 points calculation for previews (same results as `008_points.sql`) |
| `frontend/public/` | Static files, including `privacy.html` |
| `supabase/migrations/` | SQL for the table, security policies and storage bucket |
| `docs/` | `RULES.md` (the rules, source of truth) |
| `.github/workflows/ci.yml` | The CI workflow |
| `.github/workflows/keep-alive.yml` | Scheduled ping so the Supabase free tier does not pause |
| `PLAN.md` | Historical v1 plan and task list |

## Deployment and CI

Every pull request to `main`, and every push to `main` or `dev`, runs GitHub Actions: install, lint, test, build. Work happens on `dev`; `main` is production and is updated through a pull request. Vercel builds `frontend/` and deploys the `main` branch to the live URL (other branches get preview deployments). 

## Operations

- **Account deletion:** deleting the auth user removes their `entries` rows but not their files. Also delete the user's folder `<user_id>/` in the `entry-files` bucket.
- **Keep-alive:** scheduled workflows run only from `main`, and GitHub disables them after 60 days of repository inactivity. Re-enable it in the Actions tab if that happens.

## Documentation

The point rules themselves are in [docs/RULES.md](docs/RULES.md).

## Privacy

See the [privacy policy](https://actitracker.vercel.app/privacy.html) (source: `frontend/public/privacy.html`).

## Status

An unofficial personal tool, **not** endorsed by BMSCE. Points are self-entered and are not an official record. Some rules are still waiting for an answer from the Dean, Student Affairs; the app uses the defaults documented in [docs/RULES.md](docs/RULES.md).

## License

No license yet (all rights reserved).
