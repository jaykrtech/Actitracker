# ActiTracker v1 Plan
> This is the historical v1 plan, kept for reference. For current behaviour see README.md, CHANGELOG.md and docs/RULES.md.

## Decisions
- Remove the Express backend. Frontend (React+Vite) talks to Supabase directly with supabase-js.
- Supabase Auth, Google sign-in only, restricted to @bmsce.ac.in (enforced in database RLS policies, not just the UI).
- Row Level Security: each user can only read/write their own rows and their own storage folder.
- Certificates in a PRIVATE storage bucket, viewed via signed URLs. No Google Docs viewer.
- Points come from a rules config file (frontend/src/rules/). Activity types: fixed, per-unit, assessed (user enters certified points up to max).
- Caps: 20 per activity AND 20 per category, whole degree. Each fest (PHASESHIFT, UTSAV) has its own 20 cap. Publications and Patents have separate 20 caps. Report submission gives 0 points.
- Same work at multiple stages (paper submitted -> published, patent filed -> granted): only the highest stage counts. Later entry links to the earlier one.
- Counted vs excess points are COMPUTED from all entries ordered by event date, never stored.
- Open rule questions (60 college / 40 NGO grouping, project "winner", DPC points, seminars vs value-added courses, sponsorship rounding) are pending with the Dean. Do not guess them in code.
- Hosting: Vercel (frontend) + Supabase free tier.

## M0 Cleanup and test setup
- [x] T0.1 Fix lint, add Vitest. Accept: `npm run lint` 0 errors, `npm run build` succeeds, `npm test` passes.

## M1 Auth + direct Supabase (walking skeleton)
- [x] T1.1 SQL migration in supabase/migrations/: new certificates table (user_id, category_id, activity_id, criteria_id, event_name, points, units, event_datetime, file_path, supersedes_id, created_at), RLS policies with @bmsce.ac.in check, private bucket + per-user-folder storage policies. Accept: SQL runs in Supabase dashboard without errors.
- [x] T1.2 Supabase client in frontend via VITE_SUPABASE_URL and VITE_SUPABASE_ANON_KEY (.env.example committed, .env ignored). Google login/logout screen. Accept: college account logs in; non-college account rejected.
- [x] T1.3a Frontend uses Supabase directly: upload/list/view (signed URLs)/delete via supabase-js. Accept: add/view/delete work in browser; a second account cannot see the first account's certificates.
- [x] T1.3b Delete backend, drop old table and bucket (destructive, needs approval).

## M2 Rules engine
- [x] T2.0 Rules spec in docs/RULES.md + architecture conventions.
- [x] T2.1 Rules data (frontend/src/rules/rulesData.js) + pure engine (frontend/src/rules/engine.js) implementing docs/RULES.md sections 3–4, with all tests from section 6. PENDING-DEAN items use RULES.md defaults. Accept: `npm test` passes.
- [x] T2.2 Upload form: Category -> Activity -> Criteria dropdowns, points auto-filled (or entered up to max for assessed), event name required, date+time input, certificate required. Accept: manual check.
- [x] T2.3 Over-cap entries saved as excess with a notification naming the cap and reason. Accept: manual check + tests.
- [x] T2.4 Dashboard grouped by category: per-category progress, counted total vs target, excess shown separately. Accept: manual check.

## M3 Edit and profile
- [x] T3.1 Edit event name and date/time only; to change points, delete the entry and add it again (certificate stays required). Accept: tests + manual check.
- [x] T3.2 Profile: regular (100) / lateral (75) target; per-year 30-point minimum warning. Accept: manual check.
- [x] T3.3 Delete recalculates; excess can become counted. Accept: tests. (Verified manually: delete recalculates via the engine.)

## M4 Hardening and deploy
- [x] T4.0 DB: column privileges, UPDATE only on event_name and event_datetime so points can't be changed via the API (committed as T4.5, 1c084e4).
- [x] T4.1 File validation: PDF/JPG/PNG only, size limit (client + bucket). Accept: wrong type/oversize rejected with message.
- [x] T4.2 Error handling and loading states; no bare alert().
- [x] T4.3 CI workflow (.github/workflows/ci.yml): lint, test, build on PRs to main and pushes to main/dev.
- [x] T4.4 PR dev→main + branch protection on main (require "Lint, test, build").
- [x] Dependency audit before the T4.5 deploy: `npm audit fix`, 0 vulnerabilities (781e47c).
- [x] T4.5 Deploy to Vercel from main; Supabase Site/Redirect URLs; Google OAuth JS origins; publish consent screen. Accept: login works on live URL.
- [x] T4.6 Keep-alive scheduled job so the Supabase free tier does not pause.
- [x] T4.7 Friendly network error text ("Couldn't reach the server…" instead of "TypeError: Failed to fetch").
- [x] T4.8 Live smoke test with 2 college accounts.
- [x] T4.9 Documentation corrections.
- [x] T4.10 v1.0.1 privacy fix: image compression no longer loads a script from a third-party CDN.

## Backlog (not v1)
- Google Drive storage option (v1.1)
- Server-side cap enforcement
- Export all my data
- Installable PWA
- Backups
- If a save fails offline, the friendly network message replaces the 'uploaded file could not be cleaned up' note (T4.7 known limitation).
