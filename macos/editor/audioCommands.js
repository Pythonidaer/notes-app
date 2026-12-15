import { Fragment } from "@tiptap/pm/model";
import { TextSelection } from "@tiptap/pm/state";

/** Every audio figure for `storagePath`, last first so deletions keep earlier positions valid. */
function audioFigures(doc, storagePath) {
  const found = [];
  doc.descendants((node, pos) => {
    if (node.type.name === "noteAudio" && node.attrs.storagePath === storagePath) found.push({ node, pos });
    return !node.isAtom;
  });
  return found.reverse();
}

/**
 * Adds an audio figure and an empty line for typing after it.
 * An empty line is replaced; otherwise the figure goes after the block holding the caret,
 * so a title, list, or table is never split.
 */
export function insertAudioTransaction(state, attrs) {
  const { schema } = state;
  const figure = schema.nodes.noteAudio.create(attrs);
  const after = schema.nodes.paragraph.create();
  const nodes = Fragment.from([figure, after]);
  const { $from } = state.selection;
  const tr = state.tr;
  let start;
  if ($from.depth === 0) {
    start = state.selection.from;
    tr.insert(start, nodes);
  } else {
    const block = $from.node(1);
    const before = $from.before(1);
    if (block.type.name === "paragraph" && block.content.size === 0) {
      start = before;
      tr.replaceWith(before, before + block.nodeSize, nodes);
    } else {
      start = $from.after(1);
      tr.insert(start, nodes);
    }
  }
  const cursor = start + figure.nodeSize + 1;
  tr.setSelection(TextSelection.near(tr.doc.resolve(Math.min(cursor, tr.doc.content.size))));
  return tr.scrollIntoView();
}

/** Stores the finished file size on every figure for `storagePath`, or returns null when there is none. */
export function describeAudioTransaction(state, storagePath, sizeBytes) {
  const figures = audioFigures(state.doc, storagePath);
  if (!figures.length || !Number.isInteger(sizeBytes) || sizeBytes < 0) return null;
  const tr = state.tr;
  for (const { node, pos } of figures) {
    tr.setNodeMarkup(pos, null, { ...node.attrs, sizeBytes });
  }
  return tr;
}

/** Renames every figure for `storagePath`, or returns null when there is none. */
export function renameAudioTransaction(state, storagePath, fileName) {
  const figures = audioFigures(state.doc, storagePath);
  if (!figures.length) return null;
  const tr = state.tr;
  for (const { node, pos } of figures) {
    tr.setNodeMarkup(pos, null, { ...node.attrs, fileName });
  }
  return tr;
}

/** Removes every figure for `storagePath` from the note, or returns null when there is none. */
export function removeAudioTransaction(state, storagePath) {
  const figures = audioFigures(state.doc, storagePath);
  if (!figures.length) return null;
  const tr = state.tr;
  for (const { node, pos } of figures) {
    tr.delete(pos, pos + node.nodeSize);
  }
  return tr;
}

/**
 * Puts transcript paragraphs directly after the first figure for `storagePath`.
 * Each paragraph records its clip in `data-nn-transcript-for`.
 */
export function insertTranscriptTransaction(state, storagePath, paragraphs) {
  const figures = audioFigures(state.doc, storagePath);
  const lines = (Array.isArray(paragraphs) ? paragraphs : [])
    .map((text) => String(text ?? "").trim())
    .filter(Boolean);
  if (!figures.length || !lines.length) return null;
  const { node, pos } = figures[figures.length - 1];
  const { schema } = state;
  const nodes = lines.map((text) => schema.nodes.paragraph.create({ transcriptFor: storagePath }, schema.text(text)));
  return state.tr.insert(pos + node.nodeSize, Fragment.from(nodes)).scrollIntoView();
}
