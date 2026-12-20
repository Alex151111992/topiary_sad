import js from '@eslint/js';
import globals from 'globals';

export default [
  { ignores: ['node_modules/', 'dist/', 'coverage/'] },
  js.configs.recommended,
  {
    // Classic browser scripts loaded with <script src>: they share one global scope.
    files: ['site/**/*.js', 'vk-id/auth.js', 'vk-id/script.js'],
    languageOptions: {
      ecmaVersion: 2022,
      sourceType: 'script',
      globals: {
        ...globals.browser,
      },
    },
    rules: {
      eqeqeq: ['error', 'smart'],
      'no-eval': 'error',
      'no-implied-eval': 'error',
      'no-new-func': 'error',
      // Optional storage/parsing failures are ignored on purpose.
      'no-empty': ['error', { allowEmptyCatch: true }],
      // vk-id/auth.js defines a global status() helper over the legacy window.status.
      'no-redeclare': ['error', { builtinGlobals: false }],
      'no-useless-assignment': 'warn',
    },
  },
  {
    // shop.js uses names declared by other scripts of index.html.
    files: ['site/shop.js'],
    languageOptions: { globals: { returnMessage: 'readonly', closeGalleryModal: 'readonly' } },
  },
  {
    // k6 scripts: ES modules with k6 globals.
    files: ['loadtest/**/*.js'],
    languageOptions: { ecmaVersion: 2022, sourceType: 'module', globals: { __ENV: 'readonly', __VU: 'readonly', __ITER: 'readonly' } },
  },
  {
    files: ['**/*.mjs', 'eslint.config.js'],
    languageOptions: { ecmaVersion: 2024, sourceType: 'module', globals: { ...globals.node } },
  },
];
