# ActiTracker v1 Plan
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
- Existing data in Supabase may be deleted.
- Hosting: Vercel (frontend) + Supabase free tier.

## M0 Cleanup and test setup
- [ ] T0.1 Remove dead code: mongoose, cloudinary, multer, multer-storage-cloudinary deps; test-db.js; test-cloudinary.js; dummy.pdf; empty backend/models/. Fix lint error in RadialGauge.jsx. Accept: `npm run lint` 0 errors, `npm run build` succeeds.
- [ ] T0.2 Add Vitest to frontend with one trivial passing test. Accept: `npm test` passes.

## M1 Auth + direct Supabase (walking skeleton)
- [ ] T1.1 SQL migration in supabase/migrations/: new certificates table (user_id, category_id, activity_id, criteria_id, event_name, points, units, event_datetime, file_path, supersedes_id, created_at), RLS policies with @bmsce.ac.in check, private bucket + per-user-folder storage policies. Accept: SQL runs in Supabase dashboard without errors.
- [ ] T1.2 Supabase client in frontend via VITE_SUPABASE_URL and VITE_SUPABASE_ANON_KEY (.env.example committed, .env ignored). Google login/logout screen. Accept: college account logs in; non-college account rejected.
- [ ] T1.3 Move upload/list/delete/view to frontend via Supabase (signed URLs). Delete backend folder. Accept: add/view/delete work in browser; a second account cannot see the first account's certificates.

## M2 Rules engine
- [ ] T2.1 Rules config (frontend/src/rules/rules.js) + pure function computing counted/excess per entry with reasons (per-activity, per-category, per-fest, college/NGO group caps once confirmed, degree target, highest-stage-only). Unit tests for every cap. Accept: `npm test` passes. BLOCKED until Dean's answers.
- [ ] T2.2 Upload form: Category -> Activity -> Criteria dropdowns, points auto-filled (or entered up to max for assessed), event name required, date+time input, certificate required. Accept: manual check.
- [ ] T2.3 Over-cap entries saved as excess with a notification naming the cap and reason. Accept: manual check + tests.
- [ ] T2.4 Dashboard grouped by category: per-category progress, counted total vs target, excess shown separately. Accept: manual check.

## M3 Edit and profile
- [ ] T3.1 Edit event date/time; points change only by changing activity/criteria, certificate stays required. Accept: tests + manual check.
- [ ] T3.2 Profile: regular (100) / lateral (75) target; per-year 30-point minimum warning. Accept: manual check.
- [ ] T3.3 Delete recalculates; excess can become counted. Accept: tests.

## M4 Hardening and deploy
- [ ] T4.1 File validation: PDF/JPG/PNG only, size limit (client + bucket). Accept: wrong type/oversize rejected with message.
- [ ] T4.2 Error handling and loading states; no bare alert().
- [ ] T4.3 Deploy to Vercel; configure Supabase auth redirect URLs. Accept: login works on live URL.
- [ ] T4.4 Scheduled keep-alive ping so the Supabase free tier does not pause.

## Backlog (not v1)
- Google Drive storage option (v1.1)
- Server-side cap enforcement
- Export all my data
- Installable PWA
- Backups
