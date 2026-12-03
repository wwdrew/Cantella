// Copies the repo's GLOSSARY.md into the site, so there is one source for it. Starlight needs a `title` in frontmatter, so the
// leading "# Heading" becomes the title. Output goes to gitignored folders.
import { mkdir, readFile, rm, writeFile } from 'node:fs/promises';
import { join } from 'node:path';

const repo = new URL('../../', import.meta.url).pathname;
const docs = new URL('../src/content/docs/', import.meta.url).pathname;

async function write(source, target, extra = '') {
  const text = await readFile(source, 'utf8');
  const [, heading, body] = text.match(/^# (.+)\n([\s\S]*)$/);
  const title = JSON.stringify(heading);
  await writeFile(target, `---\ntitle: ${title}\n${extra}---\n${body}`);
}

await rm(join(docs, 'concepts'), { recursive: true, force: true });
await mkdir(join(docs, 'concepts'), { recursive: true });

await write(join(repo, 'GLOSSARY.md'), join(docs, 'concepts/glossary.md'));
// The glossary's own title is the project name; give the page a better one.
const glossary = join(docs, 'concepts/glossary.md');
await writeFile(glossary, (await readFile(glossary, 'utf8')).replace('title: "Cantella"', 'title: "Glossary"'));

