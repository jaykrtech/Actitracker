# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Architecture decisions

Target design and task list: see `PLAN.md`. The Architecture section below describes the current code, which will change per the plan.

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

Actitracker: students upload activity certificates (PDF/JPG/PNG) with title, points and event date, and track total points. Two independent npm projects (no root package.json): `backend/` (Express 5, CommonJS) and `frontend/` (Vite + React 19, ESM). `DEVELOPMENT_STATE.md` has the project history and a pending-tasks list.

## Commands

Backend (`cd backend`):
- `npm install`, then `node server.js` (listens on `PORT` or 5000). There is no dev/watch script and no test suite (`npm test` is a stub).
- Requires `backend/.env` with `SUPABASE_URL` and `SUPABASE_ANON_KEY` (and optionally `PORT`).

Frontend (`cd frontend`):
- `npm run dev` (Vite), `npm run build`, `npm run lint`, `npm run preview`. No tests configured.

## Architecture

- **Data flow**: `UploadForm.jsx` compresses images client-side (`browser-image-compression`, target <150KB), base64-encodes the file, and POSTs JSON to `/api/upload`. The backend decodes the buffer, uploads it to the Supabase Storage bucket `certificates`, then inserts a row in the Postgres `certificates` table (rolling back the storage upload if the insert fails). `App.jsx` fetches `GET /api/certificates` and sums points on the client; `CertificateList.jsx` renders cards and issues `DELETE /api/certificates/:id`; `RadialGauge.jsx` visualizes progress.
- **All backend logic is in `backend/server.js`** (three routes + a health check). Body limit is 50mb to carry base64 files.
- **API base URL is hardcoded** to `http://localhost:5000/api` in `frontend/src/api.js` (shared axios instance).
- **Column naming**: the DB uses snake_case (`date_of_event`, `file_url`, `created_at`) while the API request body uses camelCase (`dateOfEvent`). Responses return raw DB rows, so the frontend sees snake_case.
- **PDF viewing**: the frontend opens PDFs via the Google Docs viewer embed URL to avoid forced downloads.

## Gotchas

- `backend/package.json` contains unused leftover dependencies and `backend/test-*.js` scripts. They are dead code, removed in PLAN.md task T0.1. Don't build on them.
- `DELETE /api/certificates/:id` in `server.js` selects `fileUrl` and reads `certificate.fileUrl`, but the column is `file_url`, so this likely fails against the real schema. Check it before relying on delete.
- The Supabase client uses the anon key and there is no authentication; no server-side validation of points/date beyond presence checks.
