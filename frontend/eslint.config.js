import js from '@eslint/js'
import globals from 'globals'
import reactHooks from 'eslint-plugin-react-hooks'
import reactRefresh from 'eslint-plugin-react-refresh'
import { defineConfig, globalIgnores } from 'eslint/config'

export default defineConfig([
  globalIgnores(['dist']),
  {
    files: ['**/*.{js,jsx}'],
    extends: [
      js.configs.recommended,
      reactHooks.configs.flat.recommended,
      reactRefresh.configs.vite,
    ],
    languageOptions: {
      ecmaVersion: 2020,
      globals: globals.browser,
      parserOptions: {
        ecmaVersion: 'latest',
        ecmaFeatures: { jsx: true },
        sourceType: 'module',
      },
    },
    rules: {
      'no-unused-vars': ['error', { varsIgnorePattern: '^[A-Z_]' }],
    },
  },
  // Inside src/lib: only supabaseClient.js may import @supabase/*.
  // (Two blocks below never match the same file, so their options do not overwrite each other.)
  {
    files: ['src/lib/**/*.{js,jsx}'],
    ignores: ['src/lib/supabaseClient.js'],
    rules: {
      'no-restricted-imports': ['error', {
        patterns: [{
          group: ['@supabase/*'],
          message: 'Only src/lib/supabaseClient.js may import @supabase/*.',
        }],
      }],
    },
  },
  // Outside src/lib: no @supabase/* and no supabaseClient. Use the *Api modules in src/lib.
  {
    files: ['**/*.{js,jsx}'],
    ignores: ['src/lib/**'],
    rules: {
      'no-restricted-imports': ['error', {
        patterns: [
          {
            group: ['@supabase/*'],
            message: 'Only src/lib/supabaseClient.js may import @supabase/*.',
          },
          {
            group: ['**/supabaseClient', '**/supabaseClient.js'],
            message: 'Do not import supabaseClient outside src/lib. Use a module in src/lib (authApi, entriesApi, profileApi).',
          },
        ],
      }],
    },
  },
])
