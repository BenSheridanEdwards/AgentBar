// Opt-in declarative-style warnings for plugin TypeScript. Run via Scripts/lint-declarative.sh.
// Not part of `make check`, Scripts/lint.sh, or CI; oxlint remains the gating JavaScript linter.
import { createRequire } from "node:module";

const require = createRequire(new URL("./.build/lint-tools/eslint/package.json", import.meta.url));
const tsParser = require("@typescript-eslint/parser");

const LOOP_ALTERNATIVES = "map/filter/reduce/flatMap/some/every/find/Object.entries/Array.from";

export default [
  {
    files: ["Sources/CodexBarCore/Resources/Plugins/*.ts"],
    languageOptions: {
      ecmaVersion: 2022,
      sourceType: "script",
      parser: tsParser,
    },
    linterOptions: {
      reportUnusedDisableDirectives: "off",
    },
    rules: {
      "no-restricted-syntax": [
        "warn",
        {
          selector: "ForStatement",
          message: `[ForStatement] Prefer declarative iteration: ${LOOP_ALTERNATIVES} instead of a for loop.`,
        },
        {
          selector: "ForInStatement",
          message:
            "[ForInStatement] Prefer Object.keys/Object.entries with map/filter/reduce/flatMap/some/every/find/Array.from instead of for...in.",
        },
        {
          selector: "ForOfStatement[await=false]",
          message: `[ForOfStatement] Prefer ${LOOP_ALTERNATIVES} instead of for...of.`,
        },
        {
          selector: "WhileStatement",
          message: `[WhileStatement] Prefer declarative iteration (${LOOP_ALTERNATIVES}) instead of while.`,
        },
        {
          selector: "DoWhileStatement",
          message: `[DoWhileStatement] Prefer declarative iteration (${LOOP_ALTERNATIVES}) instead of do...while.`,
        },
      ],
      "no-param-reassign": ["warn", { props: true }],
      "no-var": "warn",
      "no-plusplus": "warn",
      "prefer-const": "warn",
      "prefer-arrow-callback": "warn",
      "array-callback-return": "warn",
    },
  },
];
