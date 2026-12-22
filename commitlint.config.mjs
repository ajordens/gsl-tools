const dependabotCoAuthor = 'Co-authored-by: dependabot[bot] <49699333+dependabot[bot]@users.noreply.github.com>';

export default {
  extends: ['@commitlint/config-conventional'],
  defaultIgnores: false,
  plugins: [{
    rules: {
      'project-message-policy': ({ raw }) => {
        const errors = [];
        for (const [index, line] of raw.split(/\r?\n/u).entries()) {
          const length = [...line].length;
          if (length >= 120) {
            errors.push(`line ${index + 1}: ${length} characters; use fewer than 120`);
          }
          if (/^\s*co-authored-by\s*:/iu.test(line) && line !== dependabotCoAuthor) {
            errors.push(`line ${index + 1}: remove the Co-authored-by trailer`);
          }
        }
        return [errors.length === 0, errors.join('; ')];
      },
    },
  }],
  rules: {
    'body-leading-blank': [2, 'always'],
    'footer-leading-blank': [2, 'always'],
    'header-max-length': [0],
    'body-max-line-length': [0],
    'footer-max-line-length': [0],
    'project-message-policy': [2, 'always'],
  },
};
