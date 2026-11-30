# ActiTracker

ActiTracker helps BMSCE students track their AICTE activity points. You sign in with your college Google account, upload certificates, and the app works out how many points count after the caps in the college guidelines.

**Live:** https://actitracker.vercel.app

## Key features

- Google sign-in, restricted to `@bmsce.ac.in` accounts (enforced in the database, not only in the UI).
- Add an entry by choosing Category → Activity → Criteria. Points come from the rules, not from what you type (except "assessed" activities, where you enter the points on your certificate up to a maximum).
- Certificate upload (PDF, JPG or PNG, up to 2 MB). Images are compressed in the browser first. Files are private and open through short-lived links.
- Dashboard with progress against your target (100 for regular entry, 75 for lateral entry), per-category progress, and points that are over a cap shown separately as "excess".
- Per-academic-year view with a warning when a year is below 30 points.
- Edit an entry's name and date, or delete it (the totals are recalculated).
- Entries that upgrade an earlier one (paper submitted → published, patent filed → granted) count only at the highest stage.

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

The app throws at start-up if either is missing. To run it against your own Supabase project, apply the SQL files in `supabase/migrations/` in order, using the Supabase SQL editor, and set up Google sign-in. See the [project guide](docs/PROJECT_GUIDE.md).

## Scripts

Run from `frontend/`.

| Command | What it does |
|---|---|
| `npm run dev` | Start the Vite dev server |
| `npm run lint` | Run ESLint |
| `npm test` | Run the Vitest tests once |
| `npm run build` | Build to `frontend/dist/` |
| `npm run preview` | Serve the built app locally |

## Project structure

| Path | Contents |
|---|---|
| `frontend/` | The whole app (Vite + React) |
| `frontend/src/components/` | React components (sign-in gate, upload form, list, gauge, profile) |
| `frontend/src/lib/` | All Supabase calls (`*Api.js`) and small helpers |
| `frontend/src/rules/` | Rules data, the points engine, and their tests |
| `frontend/public/` | Static files, including `privacy.html` |
| `supabase/migrations/` | SQL for the table, security policies and storage bucket |
| `docs/` | `RULES.md` (the rules, source of truth) and `PROJECT_GUIDE.md` |
| `.github/workflows/ci.yml` | The CI workflow |
| `PLAN.md`, `CLAUDE.md` | Task list and developer conventions |

## Deployment and CI

Every pull request to `main`, and every push to `main` or `dev`, runs GitHub Actions: install, lint, test, build. Work happens on `dev`; `main` is production and is updated through a pull request. Vercel builds `frontend/` and deploys the `main` branch to the live URL (other branches get preview deployments). Details and the settings to check are in the [project guide](docs/PROJECT_GUIDE.md#10-cicd-and-deployment).

## Documentation

Full explanation of the architecture, rules engine, security model, operations and an FAQ: **[docs/PROJECT_GUIDE.md](docs/PROJECT_GUIDE.md)**. The point rules themselves are in [docs/RULES.md](docs/RULES.md).

## Privacy

See the [privacy policy](https://actitracker.vercel.app/privacy.html) (source: `frontend/public/privacy.html`).

## Status

A student project. It is **not** an official BMSCE service. Some rules are still waiting for an answer from the Dean, Student Affairs; the app uses documented defaults for them (see the guide).

## License

No license yet (all rights reserved).
