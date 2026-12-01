# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Fixed

- Image compression no longer loads a script from a third-party CDN.

## [1.0.0] - 2026-12-01

First release: a personal activity-points tracker.

### Added

- Google sign-in and sign-out.
- Add entries with category, activity and criteria selection, a required event name, event date and time, and a required certificate (PDF, JPG or PNG, with a size limit).
- View certificates and delete entries.
- Edit an entry's event name and event date/time.
- Rules engine with fixed, per-unit and assessed activity types. Points are filled in from the rules, or entered up to a maximum for assessed activities.
- Caps over the whole degree: 20 per activity and per category, a separate 20 for each fest (PHASESHIFT, UTSAV), and separate 20 caps for Publications and Patents.
- Only the highest stage counts when the same work is entered at multiple stages.
- Over-cap entries are saved as excess, with a notification naming the cap and the reason.
- Dashboard grouped by category, with per-category progress, counted total against target, and excess shown separately.
- Profile setting for the regular (100) or lateral (75) target, and yearly progress against the 30-point minimum.
- Loading states, error handling and basic accessibility improvements.
- Friendly message when the server cannot be reached.
- Public privacy policy and app description on the sign-in screen.
- README.
- Automated tests, and a CI workflow that runs lint, tests and build.
- Scheduled keep-alive workflow so the Supabase free tier does not pause.
- Deployment on Vercel with Supabase.

### Security

- Sign-in is restricted to @bmsce.ac.in accounts, enforced by database Row Level Security policies.
- Users can read and write only their own rows and storage folder.
- Certificates are kept in a private storage bucket and viewed through signed URLs.
- Entry updates are limited by column privileges to event name and event date/time.
- Dependency advisories cleared with `npm audit fix`.

### Known limitations

- v1 is a prototype in which students enter their own points. It is not for real student use. v2, with an approval workflow and roles, is planned.
- Caps are not enforced on the server.
- Some activity-point rules are awaiting confirmation from the college; the app uses the defaults in `docs/RULES.md`.
- If a save fails offline, the friendly network message replaces the "uploaded file could not be cleaned up" note.

[Unreleased]: https://github.com/jaykrtech/Actitracker/compare/v1.0.0...HEAD
[1.0.0]: https://github.com/jaykrtech/Actitracker/releases/tag/v1.0.0
