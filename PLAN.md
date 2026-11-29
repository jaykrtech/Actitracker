# ActiTracker v1 Plan
## Decisions
- Remove the Express backend. Frontend (React+Vite) talks to Supabase directly with supabase-js.
- Supabase Auth, Google sign-in only, restricted to @bmsce.ac.in (enforced in database RLS policies, not just the UI).
- Row Level Security: each user can only read/write their own rows and their own storage folder.
- Certificates in a PRIVATE storage bucket, viewed via signed URLs. No Google Docs viewer.
- Points come from a rules config file (frontend/src/rules/). Activity types: fixed, per-unit, assessed (user enters certified points up to max).
- Counted vs excess points are COMPUTED from all entries ordered by event date, never stored.
- Existing data in Supabase may be deleted.
- Hosting: Vercel (frontend) + Supabase free tier.

## M0 Cleanup and test setup
- [ ] T0.1 Remove dead code: mongoose, cloudinary, multer, multer-storage-cloudinary deps; test-db.js; test-cloudinary.js; dummy.pdf; empty backend/models/. Fix lint error in RadialGauge.jsx. Accept: `npm run lint` 0 errors, `npm run build` succeeds.
- [ ] T0.2 Add Vitest to frontend with one trivial passing test. Accept: `npm test` passes.

## M1 Auth + direct Supabase (walking skeleton)
- [ ] T1.1 SQL migration file in supabase/migrations/: new certificates table (user_id, category_id, activity_id, criteria_id, event_name, points, units, event_datetime, file_path, created_at), RLS policies with @bmsce.ac.in check, private bucket + storage policies per user folder. Accept: user runs SQL in Supabase dashboard without errors.
- [ ] T1.2 Supabase client in frontend using env vars VITE_SUPABASE_URL and VITE_SUPABASE_ANON_KEY (.env.example committed, .env ignored). Google login/logout screen. Accept: can log in with college account; non-college account is rejected.
- [ ] T1.3 Move upload/list/delete/view to frontend via Supabase (signed URLs). Delete the backend folder. Accept: add, view, delete work in browser; second account cannot see first account's certificates.

## M2 Rules engine
- [ ] T2.1 Rules config (frontend/src/rules/rules.js) from the verified rules table + pure function computing counted/excess per entry with reasons, applying per-activity, per-category, 60 college / 40 NGO, and degree caps. Unit tests for every cap. Accept: `npm test` passes.
- [ ] T2.2 Upload form: Category -> Activity -> Criteria dropdowns, points auto-filled (or entered up to max for assessed), event name required, date+time input, certificate required. Accept: manual check.
- [ ] T2.3 Over-cap entries saved as excess with a notification explaining which cap and why. Accept: manual check + tests.
- [ ] T2.4 Dashboard grouped by category with per-category progress, counted total vs target, excess shown separately. Accept: manual check.

## M3 Edit and profile
- [ ] T3.1 Edit event date/time; changing points only by changing activity/criteria, certificate stays required. Accept: tests + manual check.
- [ ] T3.2 Profile: regular (100) / lateral (75) target; per-year 30-point minimum warning. Accept: manual check.
- [ ] T3.3 Delete recalculates; excess can become counted. Accept: tests.

## M4 Hardening and deploy
- [ ] T4.1 File validation: PDF/JPG/PNG only, size limit (client + bucket setting). Accept: oversize/wrong type rejected with message.
- [ ] T4.2 Error handling and loading states; no bare alert().
- [ ] T4.3 Deploy to Vercel; configure Supabase auth redirect URLs. Accept: live URL login works.
- [ ] T4.4 Keep-alive scheduled ping so Supabase free tier does not pause.

## Backlog (not v1)
- Google Drive storage option (v1.1)
- Server-side cap enforcement
- Export all my data
- Installable PWA
- Backups
