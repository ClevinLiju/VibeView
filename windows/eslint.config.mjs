// npm run lint: real mistakes only (undefined names, unused code, unreachable code, forgotten awaits), no style.
import globals from 'globals';

/**
 * An async function of the same file whose promise is taken for its result (`if (f())`, `f().length`), or that is called without
 * await inside a `try` whose `catch` then never sees its errors (unless it catches them itself).
 */
const forgottenAwait = {
  meta: { type: 'problem', schema: [], messages: {
    value: '`{{name}}` is async: this uses its promise, not its result.',
    lost: '`{{name}}` is async: without await its errors never reach this try.',
  } },
  create: (context) => ({
    'CallExpression[callee.type="Identifier"]'(node) {
      const { name } = node.callee, p = node.parent;
      let scope = context.sourceCode.getScope(node);
      while (scope && !scope.set.has(name)) scope = scope.upper;
      const def = scope?.set.get(name).defs[0];
      const fn = def?.type === 'FunctionName' ? def.node : def?.type === 'Variable' ? def.node.init : null;
      if (!fn?.async) return;
      if (p.test === node || (p.type === 'UnaryExpression' && p.operator !== 'void') || p.type === 'BinaryExpression' || p.type === 'TemplateLiteral' || p.type === 'SpreadElement'
        || (p.type === 'LogicalExpression' && p.left === node) || (p.type === 'MemberExpression' && p.object === node && !['then', 'catch', 'finally'].includes(p.property.name))) {
        context.report({ node, messageId: 'value', data: { name } });
      }
      if (p.type !== 'ExpressionStatement' || fn.body.body?.some((s) => s.type === 'TryStatement' && s.handler)) return;
      let child = p, n = p.parent;
      while (n && !/Function/.test(n.type) && !(n.type === 'TryStatement' && n.handler && n.block === child)) { child = n; n = n.parent; }
      if (n?.type === 'TryStatement') context.report({ node, messageId: 'lost', data: { name } });
    },
  }),
};

const rules = {
  'no-undef': 'error', 'no-unused-vars': ['error', { args: 'none', caughtErrors: 'none', ignoreRestSiblings: true }],
  'no-unreachable': 'error', 'no-unreachable-loop': 'error', 'no-fallthrough': 'error',
  'no-const-assign': 'error', 'no-import-assign': 'error', 'no-func-assign': 'error', 'no-class-assign': 'error', 'no-redeclare': 'error',
  'no-dupe-args': 'error', 'no-dupe-keys': 'error', 'no-dupe-class-members': 'error', 'no-dupe-else-if': 'error', 'no-duplicate-case': 'error',
  'no-self-assign': 'error', 'no-self-compare': 'error', 'no-compare-neg-zero': 'error', 'use-isnan': 'error', 'valid-typeof': 'error',
  'no-constant-condition': ['error', { checkLoops: false }], 'no-constant-binary-expression': 'error', 'no-cond-assign': 'error',
  'no-unsafe-negation': 'error', 'no-unsafe-optional-chaining': 'error', 'no-unsafe-finally': 'error', 'no-sparse-arrays': 'error',
  'no-obj-calls': 'error', 'no-this-before-super': 'error', 'constructor-super': 'error', 'getter-return': 'error', 'no-setter-return': 'error',
  'array-callback-return': 'error', 'for-direction': 'error', 'no-loss-of-precision': 'error', 'no-debugger': 'error', 'no-eval': 'error', 'no-implied-eval': 'error',
  'no-invalid-regexp': 'error', 'no-empty-character-class': 'error', 'no-misleading-character-class': 'error',
  'no-template-curly-in-string': 'error', 'no-async-promise-executor': 'error', 'no-unused-private-class-members': 'error', 'no-unused-labels': 'error',
  'local/forgotten-await': 'error',
};

const plugins = { local: { rules: { 'forgotten-await': forgottenAwait } } };
const node = { ...globals.node, ...globals.commonjs };

export default [
  { ignores: ['node_modules/', 'dist/', 'renderer/dist/', 'engine/'] },
  { files: ['**/*.js'], plugins, rules, languageOptions: { ecmaVersion: 'latest', sourceType: 'commonjs', globals: node }, linterOptions: { reportUnusedDisableDirectives: 'error' } },
  { files: ['**/*.mjs'], plugins, rules, languageOptions: { ecmaVersion: 'latest', sourceType: 'module', globals: globals.nodeBuiltin } },
  { files: ['dev/ui-test.js'], languageOptions: { globals: { ...node, document: 'readonly', getComputedStyle: 'readonly' } } },   // functions that run in the page
  { files: ['renderer/src/**/*.js'], languageOptions: { sourceType: 'module', globals: { ...Object.fromEntries(Object.keys(node).map((k) => [k, 'off'])), ...globals.browser } } },
];
