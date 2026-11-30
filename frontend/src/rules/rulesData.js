// Rules as data. Source of truth: docs/RULES.md section 4.
// IDs are permanent (stored in the DB). Never rename or delete; set `retired: true` instead.
// A missing `retired` means the item is active. Retired items still count for existing entries.
// Calculation logic lives only in engine.js.

export const TARGETS = { regular: 100, lateral: 75 }; // G1, CONFIRMED (a target, not a cap)
export const GROUP_CAPS = { college: 60, ngo: 40 }; // G3/G4
export const YEARLY_MINIMUM = 30; // G5, CONFIRMED (warning only)
export const ACADEMIC_YEAR_START_MONTH = 10; // 1-12, CONFIRMED by user: academic year starts in October

export const GROUPS = {
  // PENDING-DEAN: no category is assigned to this group yet, so the cap is not applied.
  college: { label: 'College', cap: GROUP_CAPS.college },
  // PENDING-DEAN: no category is assigned to this group yet, so the cap is not applied.
  ngo: { label: 'NGO', cap: GROUP_CAPS.ngo },
};

const fixed = (id, label, points) => ({ id, label, type: 'fixed', points });
const assessed = (id, label, max) => ({ id, label, type: 'assessed', max });

// Shared by PHASESHIFT and UTSAV (same IDs and points).
const FEST_ROLES = [
  fixed('core', 'Core committee', 20),
  fixed('senior_coordinator', 'Senior coordinator', 18),
  fixed('junior_event_coordinator', 'Junior / Event coordinator', 14),
  fixed('volunteer', 'Volunteer / Event volunteer', 10),
  fixed('club_coordinator', 'Club coordinator', 18),
];

const categories = [
  {
    id: 'nss_clubs',
    label: 'NSS & club activities',
    cap: 20,
    group: null, // PENDING-DEAN: group (college 60 / ngo 40)
    activities: [
      {
        id: 'blood_donation',
        label: 'Blood donation',
        cap: 20,
        stages: false,
        criteria: [
          fixed('once_semester', 'Once in a semester', 10),
          fixed('more_than_once_year', 'More than once a year', 20),
        ],
      },
      {
        id: 'book_drive',
        label: 'Book collection drive',
        cap: 20,
        stages: false,
        criteria: [
          fixed('coordinator', 'Coordinator', 5),
          fixed('coordinator_4plus', 'Coordinator, 4 or more per year', 20),
        ],
      },
      {
        id: 'indec',
        label: 'INDEC (Industrial Engineering Club) activity',
        cap: 20,
        stages: false,
        criteria: [fixed('once_year', 'Once in a year', 20)],
      },
      {
        id: 'other_club_activity',
        label: 'Other NSS / NCC / club activity',
        cap: 20,
        stages: false,
        criteria: [assessed('certified', 'Points as certified by faculty', 20)],
      },
    ],
  },
  {
    id: 'professional_bodies',
    label: 'Professional body activities (IEEE/ACM etc.)',
    cap: 20,
    group: null, // PENDING-DEAN: group
    activities: [
      {
        id: 'leadership',
        label: 'Leadership / organising role',
        cap: 20,
        stages: false,
        criteria: [
          fixed('chair_secretary_treasurer', 'Chairman / Secretary / Treasurer', 20),
          fixed('joint_sec_vice_chair', 'Joint Secretary / Vice Chairman', 20),
          fixed('ec_member', 'EC Member', 10),
        ],
      },
    ],
  },
  {
    id: 'fest_phaseshift',
    label: 'PHASESHIFT',
    cap: 20,
    group: null, // PENDING-DEAN: group
    activities: [
      {
        id: 'phaseshift_role',
        label: 'PHASESHIFT role',
        cap: 20,
        stages: false,
        criteria: FEST_ROLES,
      },
    ],
  },
  {
    id: 'fest_utsav',
    label: 'UTSAV',
    cap: 20,
    group: null, // PENDING-DEAN: group
    activities: [
      {
        id: 'utsav_role',
        label: 'UTSAV role',
        cap: 20,
        stages: false,
        criteria: FEST_ROLES,
      },
    ],
  },
  {
    id: 'publications',
    label: 'Publications',
    cap: 20,
    group: null, // PENDING-DEAN: group
    activities: [
      {
        id: 'publication',
        label: 'Publication',
        cap: 20,
        stages: true,
        criteria: [
          fixed('wos_scopus_journal_submitted', 'WOS/Scopus journal, submitted', 10),
          fixed('wos_scopus_journal_published', 'WOS/Scopus journal, published', 20),
          fixed('scopus_conference_submitted', 'Scopus conference, submitted', 10),
          fixed('scopus_conference_published', 'Scopus conference, published', 15),
          fixed('other_published', 'Other journal/conference, published', 5),
          fixed('project_to_paper', 'Project to paper', 20),
        ],
      },
    ],
  },
  {
    id: 'patents',
    label: 'Patents',
    cap: 20,
    group: null, // PENDING-DEAN: group
    activities: [
      {
        id: 'patent',
        label: 'Patent',
        cap: 20,
        stages: true,
        criteria: [fixed('filed', 'Filing', 10), fixed('granted', 'Granted', 20)],
      },
    ],
  },
  {
    id: 'qualifying_exams',
    label: 'Qualifying exams',
    cap: 20,
    group: null, // PENDING-DEAN: group
    activities: [
      {
        id: 'exam',
        label: 'GATE / CAT / GRE / Govt. exam',
        cap: 20,
        stages: true,
        criteria: [
          fixed('appeared', 'Appeared', 5),
          fixed('qualified', 'Qualified', 10),
          fixed('good_national_rank', 'Good national ranking', 20),
          fixed('govt_exam_cleared', 'Cleared Govt. exam', 20),
        ],
      },
    ],
  },
  {
    id: 'health',
    label: 'Health-related activities',
    cap: 20,
    group: null, // PENDING-DEAN: group
    activities: [
      {
        id: 'walkathon',
        label: 'Walkathon, 10,000 steps/day via the IMPACT app',
        cap: 20,
        stages: false,
        criteria: [
          {
            id: 'per_day',
            label: 'Per day walked',
            type: 'perUnit',
            pointsPerUnit: 2,
            unit: 'days',
            minUnits: 1,
            step: 1,
          },
        ],
      },
    ],
  },
  {
    id: 'value_added_courses',
    label: 'Value-added courses',
    cap: 20,
    group: null, // PENDING-DEAN: group
    activities: [
      {
        id: 'course',
        label: 'Value-added course',
        cap: 20,
        stages: false,
        criteria: [
          fixed('one_week', 'One-week course', 10),
          fixed('two_weeks_plus', 'Two weeks or more', 20),
        ],
      },
    ],
  },
  {
    // PENDING-DEAN: this may be the same category as value-added courses. Default: a separate category.
    id: 'seminars_workshops',
    label: 'Seminars / workshops, participation',
    cap: 20,
    group: null, // PENDING-DEAN: group
    activities: [
      {
        id: 'participation',
        label: 'Seminar / workshop participation',
        cap: 20,
        stages: false,
        criteria: [assessed('certified', 'Points as certified', 20)],
      },
    ],
  },
  {
    id: 'teaching_govt_school',
    label: 'Teaching government school students',
    cap: 20,
    group: null, // PENDING-DEAN: group
    activities: [
      {
        id: 'teaching',
        label: 'Teaching',
        cap: 20,
        stages: false,
        criteria: [assessed('certified', 'Points as certified by faculty', 20)],
      },
    ],
  },
  {
    id: 'teaching_online_ngo',
    label: 'Teaching online with Free Vidya / NGOs',
    cap: 20,
    group: null, // PENDING-DEAN: group
    activities: [
      {
        id: 'teaching',
        label: 'Online teaching',
        cap: 20,
        stages: false,
        criteria: [assessed('certified', 'Points as certified by faculty', 20)],
      },
    ],
  },
  {
    id: 'national_events',
    label: 'National events by NGOs (e.g. All India Essay Writing)',
    cap: 20,
    group: null, // PENDING-DEAN: group
    activities: [
      {
        id: 'national_event',
        label: 'National event',
        cap: 20,
        stages: false,
        criteria: [fixed('participation', 'Participation', 10), fixed('winner', 'Winner', 20)],
      },
    ],
  },
  {
    id: 'project_beyond_curriculum',
    label: 'Project beyond the curriculum, solving a societal problem',
    cap: 20,
    group: null, // PENDING-DEAN: group
    activities: [
      {
        id: 'project',
        label: 'Project',
        cap: 20,
        stages: false,
        criteria: [
          fixed('project', 'Project completed', 10),
          fixed('national_competition', 'Entered in a national-level competition', 20),
          // PENDING-DEAN: the meaning of "20 for a winner" is unclear. Not included until answered.
        ],
      },
    ],
  },
  {
    id: 'club_coordinator',
    label: 'Club coordinator (organised at least 10 events)',
    cap: 20,
    group: null, // PENDING-DEAN: group
    activities: [
      {
        id: 'coordinator',
        label: 'Club coordinator role',
        cap: 20,
        stages: false,
        criteria: [
          fixed('main_coordinator', 'Main coordinator', 20),
          fixed('coordinator', 'Coordinator', 10),
        ],
      },
    ],
  },
  {
    id: 'class_representative',
    label: 'Class Representative',
    cap: 20,
    group: null, // PENDING-DEAN: group
    activities: [
      {
        id: 'class_rep',
        label: 'Class Representative',
        cap: 20,
        stages: false,
        criteria: [
          {
            id: 'per_year',
            label: 'Per year served',
            type: 'perUnit',
            pointsPerUnit: 5,
            unit: 'years',
            minUnits: 1,
            step: 1,
          },
        ],
      },
    ],
  },
  {
    id: 'dept_seminar_organizing',
    label: 'Organising a department seminar/webinar',
    cap: 5,
    group: null, // PENDING-DEAN: group
    activities: [
      {
        id: 'organizer',
        label: 'Organiser',
        cap: 5,
        stages: false,
        criteria: [assessed('certified', 'Points as certified', 5)],
      },
    ],
  },
  {
    id: 'sponsorship',
    label: 'Securing sponsorship for events',
    cap: 20,
    group: null, // PENDING-DEAN: group
    activities: [
      {
        id: 'sponsorship',
        label: 'Sponsorship obtained',
        cap: 20,
        stages: false,
        criteria: [
          {
            id: 'per_rupee',
            label: 'Per ₹ obtained',
            type: 'perUnit',
            pointsPerUnit: 0.0001, // 1 point per ₹10,000
            unit: '₹',
            minUnits: 1,
            // PENDING-DEAN: rounding step (exact proportion, 0.5, or whole ₹25,000 blocks). Default 0.1.
            step: 0.1,
          },
        ],
      },
    ],
  },
];

export const rules = {
  categories,
  groups: GROUPS,
  targets: TARGETS,
  yearlyMinimum: YEARLY_MINIMUM,
  academicYearStartMonth: ACADEMIC_YEAR_START_MONTH,
};

export default rules;
