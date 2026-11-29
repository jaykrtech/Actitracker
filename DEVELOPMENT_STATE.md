# DEVELOPMENT_STATE.md

## Current Project Status & Architecture

Actitracker is a full-stack web application designed for students to upload activity certificates (PDF, JPG, PNG), input activity points, select the date of the event, track their total points, and manage (view/delete) their certificate submissions.

### Tech Stack & Dependencies

#### Frontend (`/frontend`)
*   **Framework**: React (built with Vite)
*   **Icons**: `lucide-react`
*   **Styling**: Premium custom Vanilla CSS (dark mode, responsive grids, custom scrollbars, **glassmorphic panels**, **hardware-accelerated animations**)
*   **Image Handling**: `browser-image-compression` (for client-side compression)
*   **Animations**: `framer-motion` (for Radial Gauge and potential future animations)
*   **Core Dependencies** (from `package.json`):
    *   `react`, `react-dom`
    *   `lucide-react`
    *   `axios` (for server communication)
    *   `browser-image-compression`
    *   `framer-motion`

#### Backend (`/backend`)
*   **Runtime**: Node.js with Express framework
*   **Database**: **Supabase PostgreSQL** (via `@supabase/supabase-js` client)
*   **Storage**: **Supabase Storage** (via `@supabase/supabase-js` client for file uploads/deletions)
*   **Core Dependencies** (from `package.json`):
    *   `express`
    *   `dotenv`
    *   `cors`
    *   `@supabase/supabase-js`

---

## Technical Architecture & Flow

```
┌────────────────────────────────────────────────────────────────────────┐
│                              FRONTEND (React)                          │
├──────────────────────────────────────┬─────────────────────────────────┤
│ 1. UploadForm.jsx (Title, Points,    │ 2. CertificateList.jsx (Grid    │
│    Event Date, File Base64 Upload,   │    view, PDF viewer, Delete)    │
│    Image Compression)                │                                 │
└──────────────────┬───────────────────┴────────────────┬────────────────┘
                   │ (HTTP POST with Base64 JSON)       │ (HTTP DELETE)
                   ▼                                    ▼
┌────────────────────────────────────────────────────────────────────────┐
│                              BACKEND (Express)                         │
├────────────────────────────────────────────────────────────────────────┤
│ - Supabase Client handles Storage upload (certificates bucket)         │
│ - Supabase Client inserts metadata to Postgres (certificates table)    │
└──────────────────┬─────────────────────────────────────────────────────┘
                   ▼
┌──────────────────────────────────────┬─────────────────────────────────┐
│           SUPABASE STORAGE           │       SUPABASE POSTGRESQL       │
│ (Hosts PDFs and images in 'certificates' bucket) │ (Stores JSON documents/metadata in 'certificates' table)│
└──────────────────────────────────────┴─────────────────────────────────┘
```

### Communication Details
1.  **GET `/api/certificates`**: Fetches all certificates from Supabase PostgreSQL. The frontend calculates the total points on the fly and maps over the array to display card details.
2.  **POST `/api/upload`**: Frontend sends a JSON payload containing `title`, `points`, `dateOfEvent`, and the Base64 encoded `file` along with `fileName` and `fileType`. The backend uses the Supabase client to upload the file to Supabase Storage and saves the metadata (including the Supabase `fileUrl`) to the Supabase PostgreSQL `certificates` table.
3.  **DELETE `/api/certificates/:id`**: Triggers a backend call to Supabase to delete the certificate record from the `certificates` PostgreSQL table and also deletes the corresponding file from the Supabase Storage `certificates` bucket.
4.  **Inline Document Viewing**: Frontend automatically detects if a `fileUrl` points to a PDF. If it does, it displays the document inline using a Google Docs Viewer embed URL (`https://docs.google.com/viewer?url=...&embedded=true`) inside a new tab, preventing blank-tab silent downloads.

---

## Upstream Relay Objectives (Completed & Pending)

We are preparing to upgrade the prototype to production readiness by executing the following objectives:

### Completed Objectives:
1.  **Client-Side Certificate Image Compression**:
    *   Implemented client-side compression using `browser-image-compression` to shrink images to under **150KB** before transmission, reducing network load and storage footprint.
    *   Frontend `UploadForm.jsx` now converts compressed/original files to Base64 and sends them as JSON.
2.  **Supabase PostgreSQL Migration**:
    *   Backend database migrated entirely from MongoDB Atlas to a free-tier **Supabase PostgreSQL** cloud instance.
    *   Certificate file storage migrated from Cloudinary to **Supabase Storage** buckets, maintaining full document retrieval, downloads, and rendering.
    *   `backend/server.js` updated to use `@supabase/supabase-js` for all DB and storage operations.
    *   `backend/models/Certificate.js` is obsolete.
3.  **Premium Glassmorphic UI with Dynamic Gauges**:
    *   Implemented a modern, hardware-accelerated dark glassmorphic layout across the app.
    *   Updated `frontend/src/index.css` with a new dark-mode palette, refined glassmorphism, and custom scrollbars.
    *   Introduced an interactive, dynamic 'Radial Gauge' component (`frontend/src/components/RadialGauge.jsx`) to visualize activity points progress toward goals, integrated into `frontend/src/App.jsx`.
    *   Added smooth, hardware-accelerated `fadeInSlideUp` animations for certificate cards with staggered delays in `frontend/src/components/CertificateList.jsx`.
    *   Cleaned up `frontend/src/App.css`.

### Pending Tasks for Next Time:
*   Frontend: Implement robust error handling and user feedback for all API operations.
*   Frontend: Consider adding a loading spinner or skeleton loader for a better user experience during data fetching and uploads.
*   Frontend: Enhance responsiveness for various screen sizes, especially for the Radial Gauge and Certificate List layout.
*   Backend: Implement user authentication (e.g., Supabase Auth) to secure certificate uploads and access.
*   Backend: Add server-side validation for points and dateOfEvent.
*   General: Review and optimize performance across the application.