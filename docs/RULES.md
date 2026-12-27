# ActiTracker Rules Specification

This is the single source of truth for how activity points are calculated.
Source: BMSCE Dean–Student Affairs, "Guidelines for evaluating the AICTE activities of students towards earning activity points".
Status markers: **CONFIRMED** = verified by the user. **ASSUMED** = a current default that has not been verified. **PENDING-DEAN** = asked of the Dean, Student Affairs (email sent 2026-11-29). Until answered, the code uses the stated default and marks it with a `PENDING-DEAN` comment.

> **IDs are permanent and scoped.**
> - Category, activity and criteria IDs are stored in the database. Never rename or reuse an ID.
> - An ID only needs to be unique within its parent: a category ID among categories, an activity ID within its category, and a criteria ID within its activity. The full key is `category_id/activity_id/criteria_id`. For example, `teaching_govt_school/teaching/certified` and `teaching_online_ngo/teaching/certified` are different items.
> - If a rule's values change, edit the values. If an item is removed, mark it `retired: true` instead of deleting it (see step 1 for what that means).

---

## 1. Concepts

- **Category**: a group of activities with its own cap (e.g. NSS & clubs, max 20).
- **Activity**: one item within a category, with its own cap (e.g. blood donation, max 20).
- **Criteria**: the role or level within an activity. It decides the points.
- **Group**: an optional extra cap shared by several categories (`college` max 60, `ngo` max 40).
- **Point types**:
  - `fixed`: picking the criteria sets the points. The user cannot type them.
  - `perUnit`: points = units × pointsPerUnit, rounded **down** to the criteria's `step`. The user enters units (days, years, ₹).
  - `assessed`: the user enters the points printed on the certificate, from 0 up to `max`.

## 2. Global rules

| ID | Rule | Value | Status |
|---|---|---|---|
| G1 | Degree target | 100 regular, 75 lateral entry. This is a target, **not** a cap: points above it still count. | CONFIRMED |
| G2 | Caps | Activity cap **and** category cap both apply, across the whole degree | CONFIRMED |
| G3 | `college` group cap | 60. **Default until answered: no categories assigned (cap not applied).** | PENDING-DEAN |
| G4 | `ngo` group cap | 40. **Default until answered: no categories assigned (cap not applied).** | PENDING-DEAN |
| G5 | Yearly minimum | 30 per academic year. A warning only, never blocks. (Used in T3.2.) | CONFIRMED |
| G6 | Report submission | 0 points. Not selectable. | CONFIRMED |
| G7 | Stages of the same work | Only activities marked `stages: true` (publication, patent, exam) allow an entry to upgrade an earlier entry of the **same activity** (`supersedes_id`). Within a stage group, only the highest-points entry counts. | CONFIRMED |
| G8 | Rounding | perUnit points = floor(units × pointsPerUnit ÷ step) × step. The units themselves are not rounded. Calculate in whole tenths of a point (integers) to avoid floating-point errors, e.g. ₹38,000 = 38 tenths = 3.8. Sponsorship step: **default 0.1** (see the `sponsorship` category). | PENDING-DEAN (sponsorship step only) |
| G9 | Academic year start | October (`academicYearStartMonth = 10`), the current default. Used for the per-year view and the yearly minimum (G5). | ASSUMED |

## 3. Calculation algorithm (engine)

Input: all of a user's entries and the rules. Output: one result per entry, plus totals.

1. **Validate each entry.** Its full key `category/activity/criteria` must exist. Otherwise the entry gets `status: "invalid"`, counted 0, and a reason (e.g. `Unknown category "uncategorized"`).
   - **Retired items still count for entries that already exist.** `retired: true` only hides an item from the add form, so new entries can't use it.
2. **Work out each entry's raw points** (what the engine uses):
   - `fixed`: the criteria's points.
   - `assessed`: the stored `points`, which must be within 0..max, otherwise `invalid`.
   - `perUnit`: worked out again from the stored `units` using G8, **not capped**. For example, 12 walkathon days gives 24 raw, so the 4 points over the activity cap show up as excess.
3. **Resolve stage groups (G7).** This applies only to activities with `stages: true`, and only to entries that passed step 1.
   - Ignore any `supersedes_id` that is not among this user's valid entries, or that points to a different activity.
   - A **stage group** is every entry connected by `supersedes_id` links in either direction, so branches are handled the same as chains.
   - The group's **head** is the entry with the highest raw points. Ties go to the later `event_datetime`, then the later `created_at`, then the larger `id`.
   - Every other entry in the group gets `status: "superseded"`, counted 0, and the reason `Replaced by a higher stage: "<head event name>"`.
   - If the head is deleted, the group is worked out again and the next-highest entry counts. This is intended.
4. **Sort** the remaining valid entries by `event_datetime` ascending, then `created_at`, then `id`. Earlier events use up the caps first.
5. **For each entry, in order:**
   - `available` = the smallest of: activity cap left, category cap left, and group cap left (only if the category has a group)
   - `counted` = min(raw, available), and `excess` = raw − counted
   - status:
     - `counted` if excess = 0. This includes a valid 0-point entry.
     - `partial` if counted > 0 and excess > 0
     - `excess` if counted = 0 and raw > 0
   - For `partial` and `excess`, the reason names **every** cap that was the limiting one, e.g. `Category "NSS & club activities" maximum is 20; 20 already counted before this entry.` (format: `<Kind> "<label>" maximum is N; U already counted before this entry.`)
   - Subtract `counted` from every cap involved.
6. **Totals:** the counted total, counted per category, counted per group, the excess total, and remaining = max(0, target − counted total).

**What gets stored in `entries.points`:** the raw points, limited to the 0–20 range the database allows (`fixed` and `assessed` already are). For `perUnit`, the stored value is min(raw, 20) and is for display only. The engine always works from `units`.

**Cap notification before saving (feature 8):** before saving a new entry, run the engine on all existing entries plus the new one. If the new entry would be `partial` or `excess`, show its reason and offer "Save anyway (kept as excess)" or "Cancel".

## 4. Categories

Each category is listed with its cap and group. Under each activity (with its own cap), the criteria are given as `id`: label (type, points).

### nss_clubs: NSS & club activities (cap 20, group: none, PENDING-DEAN)
- `blood_donation`: Blood donation (cap 20)
  - `once_semester`: Once in a semester (fixed 10)
  - `more_than_once_year`: More than once a year (fixed 20)
- `book_drive`: Book collection drive (cap 20)
  - `coordinator`: Coordinator (fixed 5)
  - `coordinator_4plus`: Coordinator, 4 or more per year (fixed 20)
- `indec`: INDEC (Industrial Engineering Club) activity (cap 20)
  - `once_year`: Once in a year (fixed 20)
- `other_club_activity`: Other NSS / NCC / club activity (cap 20)
  - `certified`: Points as certified by faculty (assessed, max 20)

### professional_bodies: Professional body activities, IEEE/ACM etc. (cap 20, group: none, PENDING-DEAN)
- `leadership`: Leadership / organising role (cap 20)
  - `chair_secretary_treasurer`: Chairman / Secretary / Treasurer (fixed 20)
  - `joint_sec_vice_chair`: Joint Secretary / Vice Chairman (fixed 20)
  - `ec_member`: EC Member (fixed 10)

### fest_phaseshift: PHASESHIFT (cap 20, group: none, PENDING-DEAN)
- `phaseshift_role`: PHASESHIFT role (cap 20)
  - `core`: Core committee (fixed 20)
  - `senior_coordinator`: Senior coordinator (fixed 18)
  - `junior_event_coordinator`: Junior / Event coordinator (fixed 14)
  - `volunteer`: Volunteer / Event volunteer (fixed 10)
  - `club_coordinator`: Club coordinator (fixed 18)

### fest_utsav: UTSAV (cap 20, group: none, PENDING-DEAN)
- `utsav_role`: UTSAV role (cap 20)
  - The criteria are the same five as PHASESHIFT, with the same IDs and points.

### publications: Publications (cap 20, group: none, PENDING-DEAN)
- `publication`: Publication (cap 20, `stages: true`)
  - `wos_scopus_journal_submitted`: WOS/Scopus journal, submitted (fixed 10)
  - `wos_scopus_journal_published`: WOS/Scopus journal, published (fixed 20)
  - `scopus_conference_submitted`: Scopus conference, submitted (fixed 10)
  - `scopus_conference_published`: Scopus conference, published (fixed 15)
  - `other_published`: Other journal/conference, published (fixed 5)
  - `project_to_paper`: Project to paper (fixed 20)

### patents: Patents (cap 20, group: none, PENDING-DEAN)
- `patent`: Patent (cap 20, `stages: true`)
  - `filed`: Filing (fixed 10)
  - `granted`: Granted (fixed 20)

### qualifying_exams: Qualifying exams (cap 20, group: none, PENDING-DEAN)
- `exam`: GATE / CAT / GRE / Govt. exam (cap 20, `stages: true`)
  - `appeared`: Appeared (fixed 5)
  - `qualified`: Qualified (fixed 10)
  - `good_national_rank`: Good national ranking (fixed 20)
  - `govt_exam_cleared`: Cleared Govt. exam (fixed 20)

### health: Health-related activities (cap 20, group: none, PENDING-DEAN)
- `walkathon`: Walkathon, 10,000 steps/day via the IMPACT app (cap 20)
  - `per_day`: Per day walked (perUnit, 2 per day, unit "days", whole days ≥ 1, step 1)

### value_added_courses: Value-added courses (cap 20, group: none, PENDING-DEAN)
- `course`: Value-added course (cap 20)
  - `one_week`: One-week course (fixed 10)
  - `two_weeks_plus`: Two weeks or more (fixed 20)

### seminars_workshops: Seminars / workshops, participation (cap 20, group: none, PENDING-DEAN)
> PENDING-DEAN: this may be the same category as value-added courses. **Default: a separate category.**
- `participation`: Seminar / workshop participation (cap 20)
  - `certified`: Points as certified (assessed, max 20)

### teaching_govt_school: Teaching government school students (cap 20, group: none, PENDING-DEAN)
- `teaching`: Teaching (cap 20)
  - `certified`: Points as certified by faculty (assessed, max 20)

### teaching_online_ngo: Teaching online with Free Vidya / NGOs (cap 20, group: none, PENDING-DEAN)
- `teaching`: Online teaching (cap 20)
  - `certified`: Points as certified by faculty (assessed, max 20)

### national_events: National events by NGOs, e.g. All India Essay Writing (cap 20, group: none, PENDING-DEAN)
- `national_event`: National event (cap 20)
  - `participation`: Participation (fixed 10)
  - `winner`: Winner (fixed 20)

### project_beyond_curriculum: Project beyond the curriculum, solving a societal problem (cap 20, group: none, PENDING-DEAN)
- `project`: Project (cap 20)
  - `project`: Project completed (fixed 10)
  - `national_competition`: Entered in a national-level competition (fixed 20)
  - PENDING-DEAN: the meaning of "20 for a winner" is unclear. Not included until answered.

### club_coordinator: Club coordinator, organised at least 10 events (cap 20, group: none, PENDING-DEAN)
- `coordinator`: Club coordinator role (cap 20)
  - `main_coordinator`: Main coordinator (fixed 20)
  - `coordinator`: Coordinator (fixed 10)

### class_representative: Class Representative (cap 20, group: none, PENDING-DEAN)
- `class_rep`: Class Representative (cap 20)
  - `per_year`: Per year served (perUnit, 5 per year, unit "years", whole years ≥ 1, step 1)

### dept_seminar_organizing: Organising a department seminar/webinar (cap 5, group: none, PENDING-DEAN)
- `organizer`: Organiser (cap 5)
  - `certified`: Points as certified (assessed, max 5)

### sponsorship: Securing sponsorship for events (cap 20, group: none, PENDING-DEAN)
- `sponsorship`: Sponsorship obtained (cap 20)
  - `per_rupee`: Per ₹ obtained (perUnit, 0.0001 per ₹, i.e. 1 per ₹10,000, unit "₹", whole rupees ≥ 1, step 0.1, PENDING-DEAN)
  - PENDING-DEAN: the rounding step (exact proportion, 0.5, or whole ₹25,000 blocks).

## 5. Not yet included (do NOT add to rulesData)

- **Department Placement Coordinator (DPC):** no points are stated in the guidelines. PENDING-DEAN.
- **Project beyond the curriculum, "winner":** the meaning is unclear. PENDING-DEAN.

## 6. Required engine tests (minimum)

1. A fixed criteria fills in the correct points, and an assessed value above its max is rejected.
2. Activity cap: two blood donations at 10 + 20 give counted 10 + 10, the second `partial`.
3. Category cap: blood donation 20 + INDEC 20 give 20 + 0, the second `excess` with a category reason.
4. Separate categories don't share caps: PHASESHIFT core 20 + UTSAV core 20 = 40 counted.
5. Publications and patents are separate: 20 + 20 = 40 counted.
6. Upgrade chain: journal submitted 10, then published 20 superseding it, gives 0 (`superseded`) + 20.
7. A `supersedes_id` pointing to an unknown id, a different activity, or an activity without `stages: true` is ignored (the entries count independently).
8. Branching: two entries both superseding the same entry form one group, and only the highest counts.
9. Deleting the head (the entry is absent from the input) makes the next-highest entry in the group counted.
10. A retired criteria still counts for an existing entry.
11. Blood donation (`stages` not set): two "once in a semester" entries give 10 + 10 = 20 counted.
12. Order: caps are used up in event-date order, not insertion order.
13. perUnit: 12 walkathon days gives raw 24, counted 20, excess 4 (`partial`). CR 2 years gives 10. ₹38,000 sponsorship gives 3.8, and ₹38,999 gives 3.8 (this test uses the PENDING-DEAN default step of 0.1, so update it when the Dean answers).
14. Unknown category (e.g. `uncategorized`) gives `invalid`, counted 0, and the totals are unaffected.
15. Group cap logic works when a group is assigned in a **test fixture** (e.g. 4 categories × 20 in a 60 group gives 60 counted, with the last 20 `excess` and a group reason), even though no real category has a group yet.
16. The target doesn't cap: 120 valid points give a counted total of 120 and remaining 0.

## 7. Version 2 differences

Version 2 (the college approval system) calculates in the database (`supabase/migrations/008_points.sql`). The app repeats the calculation for previews (`frontend/src/points/points.js`). Both run the cases in `supabase/tests/points_fixtures.json`. Sections 1 to 6 apply, except for the following.

- **Rules** come from the rules tables, in the version for the student's admission year.
- **Only approved submissions count.** Results are given for approved submissions only.
- **Raw points** are the awarded points as stored, for every point type, even if the rule changed or was retired later. A submission whose ids are not in the student's rule version is `invalid`: it keeps its raw points but counts 0.
- **Ceiling** of a submission: `fixed` and `assessed` use the criteria's points; `perUnit` uses G8. Caps do not limit it, but it is never above 1000, the most that can be awarded.
- **Stage links** (section 3, step 3) are followed through all of the student's submissions in the activity, whatever their status, but only approved ones can count. So a rejected or withdrawn middle stage does not split one work into two.
- **Order**: `event_starts_at`, then `created_at`, then `id`, to the microsecond.
- **Target**: the lateral target for lateral entry, otherwise the regular one.
- **Per academic year**: an event belongs to the year of its start date in India (Asia/Kolkata). The dates come from the `academic_years` table, so G9 is not used. Events outside every year are listed separately.
- **"If approved" total**: approved plus pending. A pending submission is worth its claimed points if they are above 0 and not above its ceiling, otherwise its ceiling. On-hold, rejected and withdrawn ones never count.
- **Gain** of a submission that is not approved: the total with it, at its ceiling, minus the total without it. A cap is the reason for a gain of 0 only if the ceiling is above 0 and no other stage of the same work is worth as much or more.
