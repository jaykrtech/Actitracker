# RECON REPORT

## 0. NOTES

`DEVELOPMENT_STATE.md` in 5 bullets:
- Actitracker lets students upload certificates (PDF/JPG/PNG) with points and an event date. It sums the points and lets them view and delete certificates.
- The frontend is React with Vite, plus `axios`, `lucide-react`, `framer-motion` and `browser-image-compression`. The styling is custom dark glassmorphic CSS.
- The backend is Express with `@supabase/supabase-js`. It stores files in Supabase Storage (bucket `certificates`) and metadata in the Postgres `certificates` table.
- Completed work covers client-side image compression to under 150KB and the MongoDB/Cloudinary -> Supabase migration. It also covers the `RadialGauge` component and the card animations.
- Pending work covers error handling, loading skeletons, responsiveness, authentication (Supabase Auth), server-side validation of points and date, and performance.

**Latest commit vs working tree**
- HEAD `ed1fdcc` is "WIP baseline: uncommitted MVP changes before Claude Code". It sits on top of `7b5f88a`. The working tree was clean at the start of the session. The only addition is an untracked `CLAUDE.md` created by `/init`.
- `backend/models/Certificate.js` was a Mongoose schema with `title`, `points`, `dateOfEvent`, `fileUrl` and `createdAt`. HEAD deleted it, and `git diff HEAD~1 --stat` shows it as 26 deleted lines.
- Nothing in code replaced it. The Postgres `certificates` table now defines the schema, with columns `title`, `points`, `date_of_event`, `file_url` and `created_at`. `server.js` talks to that table through the Supabase client.
- The table definition (DDL) isn't in the repo, so the real schema is **unverified**.
- An empty `backend/models/` directory is still on disk.
- Other changes in HEAD: `server.js` was rewritten, `RadialGauge.jsx` was added, the CSS was reworked, `UploadForm.jsx` and `CertificateList.jsx` were changed, and `package.json` and the lockfiles were updated.

## 1. STACK

- **Frontend** (JavaScript/JSX, ESM):
  - `react` and `react-dom` 19.2.4
  - Vite 8.0.3 (installed; `^8.0.1` declared)
  - `axios` 1.14.0
  - `framer-motion` 12.40.0
  - `lucide-react` ^1.7.0
  - `browser-image-compression` ^2.0.2
  - ESLint 9
- **Backend** (JavaScript, CommonJS):
  - `express` 5.2.1
  - `@supabase/supabase-js` 2.107.0
  - `cors` ^2.8.6
  - `dotenv` ^17.3.1
  - `mongoose` ^9.3.3, `cloudinary`, `multer` and `multer-storage-cloudinary` are in `package.json` but unused.
- **Runtime here:** Node v24.14.1, npm 11.11.0.

## 2. STRUCTURE

```
Actitracker/
  CLAUDE.md  DEVELOPMENT_STATE.md  RECON_REPORT.md
  backend/   server.js  test-db.js  test-cloudinary.js  dummy.pdf  server.log(ignored)  models/(empty)  package.json
  frontend/  index.html  vite.config.js  eslint.config.js  public/  src/  package.json
             src/: main.jsx App.jsx api.js App.css index.css components/ assets/
             src/components/: UploadForm.jsx CertificateList.jsx RadialGauge.jsx
```
- **Entry points:** the backend starts at `backend/server.js`. `backend/package.json` has `"main": "index.js"`, which doesn't exist. The frontend starts at `frontend/index.html` -> `src/main.jsx` -> `App.jsx`.

## 3. RUN

- **Install:** `cd backend && npm install`, then `cd frontend && npm install`. Both `node_modules` folders already exist.
- **Backend:** `cd backend && node server.js`. It needs `backend/.env` and listens on `PORT` or 5000. There is no dev script.
- **Frontend:** `cd frontend && npm run dev`.
- **Build:** `cd frontend && npm run build`.
- **Lint:** `cd frontend && npm run lint`.
- **Test:** there's no real test script in either project.

Real build output (run with `--outDir` pointing at a scratchpad directory so `frontend/dist` was untouched):
```
vite v8.0.3 building client environment for production...
✓ 2177 modules transformed.
dist/index.html                  0.45 kB │ gzip:   0.29 kB
dist/assets/index-dW1fRuSm.css   7.02 kB │ gzip:   1.94 kB
dist/assets/index-DSjtihSr.js  411.33 kB │ gzip: 136.75 kB
✓ built in 289ms
```
Real lint output:
```
frontend/src/components/RadialGauge.jsx
   2:10  error    'motion' is defined but never used. Allowed unused vars must match /^[A-Z_]/u  no-unused-vars
  43:6   warning  React Hook useEffect has missing dependencies: 'displayedPercentage' and 'displayedPoints'. Either include them or remove the dependency array  react-hooks/exhaustive-deps
✖ 2 problems (1 error, 1 warning)
```
- The backend was not started. That would need Supabase credentials and network access, so whether it runs against the live database is **unverified**.

## 4. TESTS

- **none.** The backend `npm test` is the stub `echo "Error: no test specified" && exit 1`, and the frontend has no test script.
- `test-db.js` (MongoDB ping) and `test-cloudinary.js` (Cloudinary ping) are leftover connectivity scripts for services the app no longer uses. They were not run.

## 5. BACKEND

- **Database:** Supabase Postgres, reached through `createClient(SUPABASE_URL, SUPABASE_ANON_KEY)` in `server.js`. It connects with the anon key over HTTP, not a direct Postgres connection.
- **Routes:**
  - `GET /` is a health check.
  - `POST /api/upload` checks that the fields are present, uploads the file to Storage, and inserts a row. If the insert fails, it deletes the uploaded file.
  - `GET /api/certificates` returns all rows, newest first by `created_at`.
  - `DELETE /api/certificates/:id` looks up the row, deletes the Storage file, then deletes the row.
- **Authentication:** none. CORS is wide open (`cors()`), and no route checks identity. There are no per-user rows.
- **File receipt and storage:**
  - The file arrives as a base64 data URL inside a JSON body, with a 50mb limit.
  - The server decodes it to a Buffer and uploads it to the Storage bucket `certificates`. The path is `Date.now()-<sanitized filename>`.
  - It uses the client-supplied `fileType` as the content type, and the URL it saves is the bucket's public URL.
  - There are no multer or local uploads.

## 6. FRONTEND DATA

- It stores nothing locally. A grep for `localStorage`, `sessionStorage` and `IndexedDB` in `frontend/src` found no matches.
- All data comes from `GET /certificates`, which the page refetches after each upload or delete. Total points are computed client-side. The 100-point gauge goal is hardcoded in `App.jsx`.

## 7. FEATURE CHECKLIST

| # | Status | Files / evidence |
|---|---|---|
| F1 add event: certificate upload + points + event date/time | PARTIAL | `UploadForm.jsx`, `server.js`: upload, points and a date work. The date input is `type="date"`, so there is no time. |
| F2 store certificate and show it on dashboard | PARTIAL | `App.jsx`, `CertificateList.jsx`: cards are shown. The View link uses `cert.fileUrl`, but the API returns `file_url`, so the link is probably broken. |
| F3 total of activity points | DONE | `App.jsx` sums `cert.points` and passes the total to `RadialGauge`. |
| F4 edit event date/time | MISSING | No edit route or UI. |
| F5 add/delete certificates | PARTIAL | Add works. Delete is wired up in `CertificateList.jsx` and `server.js`, but the server selects `fileUrl`, which probably doesn't exist (section 8). |
| F6 points cannot change without certificate or event name | MISSING | Points are only required at creation, and nothing ties them to a certificate or event name. There's no edit, so they can't change afterwards in the UI. |
| F7 category dropdown, events grouped by category | MISSING | There's no category field or dropdown anywhere. |
| F8 per-category caps with rejection notification and reason | MISSING | There are no caps and no rejection notifications. |
| F9 storage choice local vs Google Drive | MISSING | Storage is Supabase only, with no local/Drive choice. |
| F10 multiple users / login | MISSING | No login or users. Everyone sees the same data. |

## 8. PROBLEMS

1. **Delete is probably broken.** `server.js` runs `.select('fileUrl')` and reads `certificate.fileUrl`, but the column is `file_url`. The Supabase query would likely error, and the route would then return 404. This is unverified against the live database.
2. **The View link is probably broken.** `CertificateList.jsx` uses `cert.fileUrl`, which is undefined for snake_case rows. `isPdf(undefined)` is falsy, and the `href` is undefined.
3. **Storage path on delete.** It uses the last URL segment as the path, which works only for the flat paths the app generates.
4. **No authentication.** Anyone can read, upload or delete.
5. **Unrestricted uploads.** The server doesn't check file type, size (beyond the 50mb body limit) or magic bytes. It trusts the client's `fileType`. Server-side validation of points is also missing: `Number(points)` can give NaN or a negative number, and the date isn't validated.
6. **Swallowed errors.** The storage-delete failure is only logged and the DB delete continues, which can leave orphaned files. The compression failure is silent, and delete errors in the UI are a bare `alert`.
7. **Hardcoded values.** The API base URL is `http://localhost:5000/api` in `frontend/src/api.js`. The 100-point goal is in `App.jsx`.
8. **Dead code and dependencies.** There's the unused Mongo/Cloudinary/multer stack and the two ping scripts. `backend/package.json` has `main: index.js`, which doesn't exist, and there's an empty `backend/models/`. `RadialGauge.jsx` has an unused `motion` import and a hooks warning.
9. **Secrets.** `.env` is untracked, and `git ls-files` shows no env file committed. Its values were not read. The `test-cloudinary.js` script prints `cloudinary.config()`, which includes the API secret, if run.
10. **Unsafe HTML.** None found. The app doesn't use `dangerouslySetInnerHTML`.
11. **Third-party viewer.** PDFs open via Google Docs viewer, which sends the public file URL to a third party.
12. **Anon key.** The backend uses the anon key rather than a service key. Whether it works depends on Supabase RLS and bucket policies, which are **unverified**.

## 9. CONFIG

- **Env var names:** the backend reads `PORT`, `SUPABASE_URL` and `SUPABASE_ANON_KEY`. `backend/.env` exists and has exactly those three keys. The frontend has no env vars and no `.env`.
- **Cloudinary and Mongo:** `test-cloudinary.js` reads `CLOUDINARY_CLOUD_NAME`, `CLOUDINARY_API_KEY` and `CLOUDINARY_API_SECRET`, and `test-db.js` reads `MONGODB_URI`. None of them are in `.env`.
- **`.gitignore` coverage:**
  - Backend: `node_modules/`, `.env`, `.npm`, `server.log` and `.DS_Store`.
  - Frontend: `node_modules`, `dist`, `dist-ssr`, `*.log`, `*.local`, and `.env`.
  - Backend has no entry for `.env.*` variants, and there's no upload folder to ignore.
  - No root `.gitignore`.

## 10. DEPLOY

- None found. There's no `vercel.json`, `netlify.toml`, `Procfile` or `Dockerfile`, and no CI config. The hardcoded localhost API URL would need changing for any deployment.
