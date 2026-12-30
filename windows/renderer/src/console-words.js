// The words of a console line that the window runs itself (`layer …`, `rmsd …`). Quotes round a whole word keep the spaces in it;
// a quote inside a word belongs to the word, as for the check of paths on another computer (networkPath in main/agent-server.js).
export const consoleWords = (line) => [...line.matchAll(/(?<!\S)(?:"([^"]*)"|'([^']*)')(?!\S)|\S+/g)].map((m) => m[1] ?? m[2] ?? m[0]);
