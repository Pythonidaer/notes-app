import { Editor, Extension } from "@tiptap/core";
import DOMPurify from "dompurify";
import { DOMParser as ProseMirrorDOMParser, DOMSerializer, Fragment } from "@tiptap/pm/model";
import { EditorState, Plugin, TextSelection } from "@tiptap/pm/state";
import { closeHistory, isHistoryTransaction } from "@tiptap/pm/history";
import { createTable } from "@tiptap/extension-table";

import {
  describeAudioTransaction,
  insertAudioTransaction,
  insertTranscriptTransaction,
  removeAudioTransaction,
  renameAudioTransaction,
} from "./audioCommands.js";
import { audioLabel, newAudioAttributes } from "./audioCard.js";
import {
  extensions, highlightColors, noteDateKey, noteFindKey,
  setAudioGeneration, setAudioMetadata, setAudioPlayback,
} from "./extensions.js";
import { backspaceAtLineStart, needsTitleLine } from "./lineStart.js";
import "./editor.css";

let quiet = false;
let generation = 0;
let documentRevision = 0;
let loadedContent;
let moveLock;
let awaitingLoadAcknowledgement = false;
let preparedAudioMove;
let nextAudioID = 0;
let rememberedSelection = null;
let lastSelection = { from: 1, to: 1 };
const originalAudio = new Map();
const protectedAudio = new Set();
// Persist the designated line's presentation without duplicating its text in the body.
const titleHeadingMarker = "<!--notes-designated-title:heading-->";

function audioOccurrences(doc) {
  const entries = [];
  doc.descendants((node, pos) => {
    if (node.type.name === "noteAudio") entries.push({ node, pos });
  });
  return entries;
}

function protectedCount(doc, key) {
  return audioOccurrences(doc).filter(({ node }) => (node.attrs.editorAudioID ?? node.attrs.storagePath) === key).length;
}

const AudioMoveLock = Extension.create({
  addProseMirrorPlugins() {
    return [new Plugin({
      filterTransaction(transaction) {
        if ((moveLock || awaitingLoadAcknowledgement) && transaction.docChanged && !transaction.getMeta(AudioMoveLock.name)) return false;
        if (!isHistoryTransaction(transaction)) return true;
        return [...protectedAudio].every((key) => protectedCount(transaction.before, key) === protectedCount(transaction.doc, key));
      },
    })];
  },
});

const editor = new Editor({
  element: document.querySelector("#editor"),
  extensions: [...extensions, AudioMoveLock],
  content: "<p></p>",
  editorProps: {
    attributes: {
      class: "noteText",
      "aria-label": "Note body",
    },
    handleDoubleClick(view, _pos, event) {
      return selectClickedTitle(view, event);
    },
    handleClick(view, _pos, event) {
      return openClickedLink(view, event);
    },
    handleKeyDown(view, event) {
      if (event.key === "Enter") return splitTitle(view);
      if (event.key === "Backspace" && !view.composing) return backspaceAtLineStart(view.state, view.dispatch);
      return false;
    },
  },
});

editor.on("selectionUpdate", ({ editor: current }) => {
  const { from, to } = current.state.selection;
  lastSelection = { from, to };
});

const purifyConfig = {
  USE_PROFILES: { html: true },
  ADD_ATTR: [
    "style",
    "target",
    "rel",
    "controls",
    "preload",
    "class",
    "data-list",
    "data-nn-storage-path",
    "data-nn-file-name",
    "data-nn-mime-type",
    "data-nn-size-bytes",
    "data-nn-uploaded-at",
    "data-nn-transcript-for",
    "data-color",
    "data-note-title",
    "colwidth",
    "colspan",
    "rowspan",
  ],
  ADD_TAGS: ["figure", "figcaption", "audio", "source"],
};

function sanitized(html) {
  return DOMPurify.sanitize(html, purifyConfig);
}

function designatedTitle(doc) {
  let title;
  doc.forEach((node, offset) => {
    if (!title && node.type.name === "noteTitle" && node.attrs.isNoteTitle) {
      title = { node, offset };
    }
  });
  return title;
}

function titleText() {
  return designatedTitle(editor.state.doc)?.node.textContent ?? "";
}

function tagOriginalAudio(figure, html) {
  const id = String(++nextAudioID);
  const holder = document.createElement("div");
  holder.append(figure.cloneNode(true));
  const parsed = ProseMirrorDOMParser.fromSchema(editor.schema).parse(holder);
  const node = audioOccurrences(parsed)[0]?.node;
  if (!node) return;
  originalAudio.set(id, { html, attrs: node.attrs });
  figure.setAttribute("data-nn-editor-audio-id", id);
}

const audioAttributeNames = {
  storagePath: "data-nn-storage-path",
  fileName: "data-nn-file-name",
  mimeType: "data-nn-mime-type",
  sizeBytes: "data-nn-size-bytes",
  uploadedAt: "data-nn-uploaded-at",
};

function savedAudioHTML(original, attrs, renderedFigure) {
  const changes = Object.entries(audioAttributeNames).filter(([key]) => original.attrs[key] !== attrs[key]);
  if (!changes.length) return original.html;

  const template = document.createElement("template");
  template.innerHTML = original.html;
  const figure = template.content.firstElementChild;
  for (const [, attribute] of changes) {
    const value = renderedFigure.getAttribute(attribute);
    if (value === null) figure.removeAttribute(attribute);
    else figure.setAttribute(attribute, value);
  }

  if (attrs.fileName !== original.attrs.fileName) {
    const caption = [...figure.children].find((child) => child.localName === "figcaption");
    if (caption) {
      const walker = document.createTreeWalker(caption, NodeFilter.SHOW_TEXT);
      const label = audioLabel(attrs);
      let replacedLabel = false;
      while (walker.nextNode()) {
        const text = walker.currentNode;
        if (!text.data.trim()) continue;
        text.data = replacedLabel ? "" : label;
        replacedLabel = true;
      }
      if (!replacedLabel) caption.append(label);
    } else {
      figure.append(renderedFigure.querySelector("figcaption").cloneNode(true));
    }
  }
  return figure.outerHTML;
}

function bodyHTML(doc = editor.state.doc) {
  const title = designatedTitle(doc);
  const content = title ? doc.content.cut(0, title.offset).append(
    doc.content.cut(title.offset + title.node.nodeSize)
  ) : doc.content;
  const container = document.createElement("div");
  container.append(DOMSerializer.fromSchema(editor.schema).serializeFragment(content));
  container.innerHTML = sanitized(container.innerHTML);
  const replacements = new Map();
  const entries = audioOccurrences(doc);
  container.querySelectorAll("figure.nn-audio-embed").forEach((figure, index) => {
    const id = figure.getAttribute("data-nn-editor-audio-id");
    figure.removeAttribute("data-nn-editor-audio-id");
    const original = originalAudio.get(id);
    const attrs = entries[index]?.node.attrs;
    if (!original || attrs?.editorAudioID !== id) return;
    const html = savedAudioHTML(original, attrs, figure);
    let slot = `notes-original-audio-${index}`;
    while (container.innerHTML.includes(slot)) slot += "-";
    figure.replaceWith(document.createComment(slot));
    replacements.set(slot, html);
  });
  const html = container.innerHTML.replace(/<!--(notes-original-audio-[0-9]+-*)-->/g,
    (marker, slot) => replacements.get(slot) ?? marker);
  return title?.node.attrs.isHeading ? titleHeadingMarker + html : html;
}

function postChange() {
  if (quiet || !loadedContent || awaitingLoadAcknowledgement) return;
  const handler = window.webkit?.messageHandlers?.noteChanged;
  if (!handler) return;
  handler.postMessage(JSON.stringify({ generation, documentRevision, title: titleText(), html: bodyHTML() }));
}

editor.on("transaction", ({ transaction }) => {
  if (transaction.docChanged) documentRevision += 1;
});
editor.on("update", postChange);

document.querySelector("#editor").addEventListener("mousedown", (event) => {
  if (event.target === event.currentTarget) {
    editor.commands.focus("end");
  }
});

editor.view.dom.addEventListener(
  "dblclick",
  (event) => {
    if (selectClickedTitle(editor.view, event)) event.stopPropagation();
  },
  true
);

function withoutPostingNoteChanges(work) {
  quiet = true;
  try {
    work();
  } finally {
    quiet = false;
  }
}

function replaceDocument(tr, state, nodes) {
  tr.replaceWith(0, state.doc.content.size, Fragment.from(nodes));
}

function titleNode(schema, text, isHeading = false) {
  const value = String(text ?? "").replace(/\r?\n/g, " ");
  return schema.nodes.noteTitle.create({ isNoteTitle: true, isHeading }, value ? schema.text(value) : null);
}

function showDate(text) {
  const next = String(text ?? "");
  const current = noteDateKey.getState(editor.state) ?? "";
  if (current === next) return;
  editor.view.dispatch(editor.state.tr.setMeta(noteDateKey, next).setMeta("addToHistory", false));
}

function loadNote(title, html, figures) {
  const holder = document.createElement("div");
  const savedHTML = String(html ?? "");
  const isHeading = savedHTML.startsWith(titleHeadingMarker);
  const body = isHeading ? savedHTML.slice(titleHeadingMarker.length) : savedHTML;
  holder.innerHTML = body.trim() ? body : "<p></p>";
  originalAudio.clear();
  protectedAudio.clear();
  const cards = [...holder.querySelectorAll("figure.nn-audio-embed[data-nn-storage-path]")];
  cards.forEach((card) => card.removeAttribute("data-nn-editor-audio-id"));
  const parsedFigures = document.createElement("div");
  if (figures?.length === cards.length && cards.every((card, index) => {
    parsedFigures.innerHTML = figures[index].html;
    return card.dataset.nnStoragePath === figures[index].path && parsedFigures.firstElementChild?.outerHTML === card.outerHTML;
  })) {
    cards.forEach((card, index) => tagOriginalAudio(card, figures[index].html));
  }
  const cleaned = holder.innerHTML.trim() || "<p></p>";
  withoutPostingNoteChanges(() => {
    editor.commands.setContent(cleaned, { emitUpdate: false });
    if (isHeading || needsTitleLine(title, editor.state.doc)) {
      editor.view.dispatch(editor.state.tr.insert(0, titleNode(editor.schema, title, isHeading)));
    }
    // One editor serves every note. Opening a note must leave the undo stack empty,
    // or Command-Z restores the note that was open before this one.
    dropUndoHistory();
  });
}

function dropUndoHistory() {
  const date = noteDateKey.getState(editor.state) ?? "";
  const fresh = EditorState.create({
    doc: editor.state.doc,
    selection: editor.state.selection,
    storedMarks: editor.state.storedMarks,
    plugins: editor.state.plugins,
  });
  editor.view.updateState(fresh);
  showDate(date);
}

function selectedBlock(state) {
  const { $from } = state.selection;
  if (!$from.parent.isTextblock) return null;
  return { node: $from.parent, pos: $from.before($from.depth), depth: $from.depth };
}

function styleBlockAsTitle() {
  return editor.chain().focus().command(({ state, tr }) => {
    const block = selectedBlock(state);
    const title = state.schema.nodes.noteTitle;
    if (!block) return false;
    if (block.node.type === title) {
      if (block.node.attrs.isHeading) tr.setNodeAttribute(block.pos, "isHeading", false);
      return true;
    }
    const previousStepCount = tr.steps.length;
    tr.setBlockType(block.pos, block.pos + block.node.nodeSize, title);
    return tr.steps.length > previousStepCount;
  }).run();
}

function applyStyledBlock(name) {
  if (!editor.isActive("noteTitle", { isNoteTitle: true })) {
    const chain = editor.chain().focus();
    if (name === "heading") return chain.setHeading({ level: 2 }).run();
    if (name === "subheading") return chain.setHeading({ level: 3 }).run();
    return chain.setParagraph().run();
  }
  return editor
    .chain()
    .focus()
    .command(({ state, tr }) => {
      const current = selectedBlock(state);
      if (!current || current.node.type.name !== "noteTitle") return false;
      const schema = state.schema;
      const type =
        name === "body" ? schema.nodes.paragraph : schema.nodes.heading;
      const attrs = name === "heading" ? { level: 2 } : name === "subheading" ? { level: 3 } : null;
      const converted = type.create(attrs, current.node.content);
      const nodes = [];
      let placed = false;
      state.doc.forEach((node, offset) => {
        if (offset === current.pos) {
          if (!placed) {
            nodes.push(titleNode(schema, ""));
            placed = true;
          }
          nodes.push(converted);
          return;
        }
        nodes.push(node);
      });
      if (!placed) nodes.unshift(titleNode(schema, ""));
      replaceDocument(tr, state, nodes);
      return true;
    })
    .run();
}

function applyHeading() {
  const { doc, selection } = editor.state;
  const title = designatedTitle(doc);
  const titleEnd = title ? title.offset + title.node.nodeSize : 0;
  if (!title || selection.from >= titleEnd || selection.to <= title.offset) {
    return applyStyledBlock("heading");
  }
  return editor.chain().focus().command(({ state, tr }) => {
    if (!title.node.attrs.isHeading) tr.setNodeAttribute(title.offset, "isHeading", true);
    if (selection.to > titleEnd) {
      tr.setBlockType(titleEnd, selection.to, state.schema.nodes.heading, { level: 2 });
    }
    return true;
  }).run();
}

function rememberSelection() {
  rememberedSelection = { ...lastSelection };
}

function takeCommandSelection() {
  const source = rememberedSelection || lastSelection;
  rememberedSelection = null;
  const size = editor.state.doc.content.size;
  if (size < 1) return null;
  const from = Math.min(Math.max(source.from, 1), size);
  const to = Math.min(Math.max(source.to, 1), size);
  return { from, to };
}

function commandChain() {
  let chain = editor.chain().focus();
  const selection = takeCommandSelection();
  if (selection) chain = chain.setTextSelection(selection);
  return chain;
}

function applyBulletedList(chain, bookmark) {
  // Prefer the Aa bookmark; fall back to the live caret.
  let empty = editor.state.selection.empty;
  let $from = editor.state.selection.$from;
  if (bookmark && bookmark.from === bookmark.to) {
    try {
      $from = editor.state.doc.resolve(bookmark.from);
      empty = true;
    } catch {
      // Keep the live selection when the bookmark is stale.
    }
  }
  const block = $from.parent;
  if (block.type.name === "codeBlock") {
    // Bulleted List after Monostyled should keep the code block. Near-miss clicks and
    // Aa focus loss often leave the caret inside it; always start the list afterward.
    if (empty && $from.parentOffset === block.content.size && block.textContent.endsWith("\n")) {
      chain.deleteRange({ from: $from.pos - 1, to: $from.pos }).exitCode();
    } else {
      const afterCode = $from.after($from.depth);
      if (afterCode < editor.state.doc.content.size) {
        chain.setTextSelection(Math.min(afterCode + 1, editor.state.doc.content.size));
      } else {
        chain.exitCode();
      }
    }
  }
  return chain.toggleBulletList().run();
}

function openClickedLink(view, event) {
  const target = event.target instanceof Element ? event.target : event.target?.parentElement;
  const link = target?.closest?.("a[href]");
  if (!link || !view.dom.contains(link)) return false;
  // Keep plain clicks for editing. Command-click opens in the default browser.
  if (!event.metaKey) return false;
  const href = String(link.getAttribute("href") || "");
  if (!/^https?:\/\//i.test(href)) return false;
  event.preventDefault();
  window.webkit?.messageHandlers?.openLink?.postMessage(href);
  return true;
}

function runCommand(command) {
  // Snapshot before commandChain consumes the bookmark via focus → setTextSelection.
  const bookmark = rememberedSelection ? { ...rememberedSelection } : { ...lastSelection };
  const chain = commandChain();
  if (command === "bold") chain.toggleBold().run();
  else if (command === "italic") chain.toggleItalic().run();
  else if (command === "underline") chain.toggleUnderline().run();
  else if (command === "strike") chain.toggleStrike().run();
  else if (command === "title") styleBlockAsTitle();
  else if (command === "heading") applyHeading();
  else if (command === "subheading" || command === "body") applyStyledBlock(command);
  else if (command === "monostyled") chain.toggleCodeBlock().run();
  else if (command === "bullet") applyBulletedList(chain, bookmark);
  else if (command === "dash") chain.toggleDashList().run();
  else if (command === "ordered") chain.toggleOrderedList().run();
  else if (command === "quote") chain.toggleBlockquote().run();
  else if (command === "task") chain.toggleTaskList().run();
  else if (command === "table") insertNoteTable();
  else if (command.startsWith("highlight:")) {
    const name = command.slice("highlight:".length);
    if (!highlightColors[name]) return;
    const current = String(editor.getAttributes("highlight").color || "");
    if (current === name) chain.unsetMark("highlight").run();
    else chain.setMark("highlight", { color: name }).run();
  }
}

function formatState() {
  let block = "body";
  if (editor.isActive("noteTitle", { isHeading: true })) block = "heading";
  else if (editor.isActive("noteTitle")) block = "title";
  else if (editor.isActive("codeBlock")) block = "monostyled";
  else if (editor.isActive("heading")) {
    const level = Number(editor.getAttributes("heading").level) || 0;
    if (level === 2) block = "heading";
    else if (level === 3) block = "subheading";
    else block = "legacy-heading";
  }
  const highlight = String(editor.getAttributes("highlight").color || "");
  return {
    bold: editor.isActive("bold"),
    italic: editor.isActive("italic"),
    underline: editor.isActive("underline"),
    strike: editor.isActive("strike"),
    block,
    highlight: highlightColors[highlight] ? highlight : "",
  };
}

function selectClickedTitle(view, event) {
  const target = event.target instanceof Element ? event.target : event.target?.parentElement;
  const title = target?.closest?.("p[data-note-title], p.note-title");
  if (!title || !view.dom.contains(title)) return false;
  const { doc, selection } = view.state;
  const $start = doc.resolve(view.posAtDOM(title, 0));
  if ($start.parent.type.name !== "noteTitle") return false;
  const clickedTitle = TextSelection.create(doc, $start.start(), $start.end());
  if (!selection.eq(clickedTitle)) view.dispatch(view.state.tr.setSelection(clickedTitle));
  event.preventDefault();
  return true;
}

function splitTitle(view) {
  const { state } = view;
  if (view.composing) return false;
  const { $from, $to } = state.selection;
  if (!$from.sameParent($to) || $from.parent.type.name !== "noteTitle") return false;
  let tr = state.tr;
  if (!state.selection.empty) tr = tr.deleteSelection();
  const at = tr.selection.$from;
  if (at.parent.type.name !== "noteTitle") return false;
  const parent = at.parent;
  const pos = at.before();
  const offset = at.parentOffset;
  const before = parent.cut(0, offset);
  const after = parent.cut(offset);
  const title = state.schema.nodes.noteTitle.create(parent.attrs, before.content);
  const paragraph = state.schema.nodes.paragraph.create(
    null,
    after.content.size ? after.content : null
  );
  tr = tr.replaceWith(pos, pos + parent.nodeSize, Fragment.from([title, paragraph]));
  const cursor = pos + title.nodeSize + 1;
  tr.setSelection(TextSelection.near(tr.doc.resolve(Math.min(cursor, tr.doc.content.size))));
  view.dispatch(tr.scrollIntoView());
  return true;
}

function insertNoteTable() {
  if (!editor.isActive("table")) {
    return editor.chain().focus().insertTable({ rows: 2, cols: 2, withHeaderRow: false }).run();
  }
  return editor
    .chain()
    .focus()
    .command(({ state, tr }) => {
      const { $from } = state.selection;
      let depth = $from.depth;
      while (depth > 0 && $from.node(depth).type.name !== "table") depth -= 1;
      if (depth === 0) return false;
      const pos = $from.after(depth);
      const table = createTable(state.schema, 2, 2, false);
      tr.insert(pos, table);
      const cursor = Math.min(pos + 2, tr.doc.content.size);
      tr.setSelection(TextSelection.near(tr.doc.resolve(cursor)));
      return true;
    })
    .run();
}

function selectText(text) {
  const needle = String(text);
  let found = null;
  editor.state.doc.descendants((node, pos) => {
    if (found != null) return false;
    if (node.isText && node.text?.includes(needle)) found = pos + node.text.indexOf(needle);
    return true;
  });
  if (found == null) return false;
  editor.chain().focus().setTextSelection(found).run();
  return true;
}

function findState() {
  return noteFindKey.getState(editor.state) || { query: "", index: 0, matches: [] };
}

function findSummary() {
  const state = findState();
  return JSON.stringify({
    count: state.matches.length,
    index: state.matches.length ? state.index : 0,
  });
}

function revealCurrentFind() {
  const current = editor.view.dom.querySelector(".find-match-current");
  current?.scrollIntoView({ block: "nearest", inline: "nearest" });
}

function setFindQuery(query) {
  editor.view.dispatch(
    editor.state.tr.setMeta(noteFindKey, { query: String(query ?? "") }).setMeta("addToHistory", false)
  );
  return findSummary();
}

function moveFind(delta) {
  const state = findState();
  if (!state.matches.length) return findSummary();
  const index = state.index < 0
    ? (delta < 0 ? state.matches.length - 1 : 0)
    : (state.index + delta + state.matches.length) % state.matches.length;
  editor.view.dispatch(editor.state.tr.setMeta(noteFindKey, { index }).setMeta("addToHistory", false));
  revealCurrentFind();
  return findSummary();
}

function replaceCurrentFind(replacement) {
  const state = findState();
  const match = state.index < 0 ? null : state.matches[state.index];
  if (!match) return findSummary();
  const tr = editor.state.tr.insertText(String(replacement ?? ""), match.from, match.to);
  tr.setMeta(noteFindKey, { index: state.index });
  editor.view.dispatch(tr);
  revealCurrentFind();
  return findSummary();
}

function replaceEveryFind(replacement) {
  const state = findState();
  if (!state.matches.length) return findSummary();
  let tr = editor.state.tr;
  const text = String(replacement ?? "");
  for (let index = state.matches.length - 1; index >= 0; index -= 1) {
    const match = state.matches[index];
    tr = tr.insertText(text, tr.mapping.map(match.from), tr.mapping.map(match.to));
  }
  tr.setMeta(noteFindKey, { index: -1 });
  editor.view.dispatch(tr);
  revealCurrentFind();
  return findSummary();
}

function dispatchIfAny(tr) {
  if (!tr) return false;
  editor.view.dispatch(tr);
  return true;
}

function clearFindHighlights() {
  editor.view.dispatch(editor.state.tr.setMeta(noteFindKey, { clear: true }).setMeta("addToHistory", false));
}

function moveContent() {
  return { title: titleText(), html: bodyHTML() };
}

function makeAudioMovePatch() {
  const { entry, card } = preparedAudioMove;
  const node = entry?.node ?? card;
  const key = node.attrs.editorAudioID ?? node.attrs.storagePath;
  const tr = editor.state.tr;
  if (entry) tr.delete(entry.pos, entry.pos + node.nodeSize);
  else tr.insert(tr.doc.content.size, card);
  if (!tr.docChanged || protectedCount(tr.doc, key) !== protectedCount(tr.before, key) + (entry ? -1 : 1)) return null;
  return { tr, key };
}

window.notesEditor = {
  practiceSnapshot(expectedGeneration) {
    if (generation !== expectedGeneration || awaitingLoadAcknowledgement || !loadedContent) {
      return JSON.stringify({ status: "loading" });
    }
    if (editor.view.composing) return JSON.stringify({ status: "composing" });
    return JSON.stringify({ status: "ready", generation, documentRevision, ...moveContent() });
  },
  audioMoveSelection(position) {
    const paths = [];
    let index = -1;
    editor.state.doc.descendants((node, pos) => {
      if (node.type.name !== "noteAudio") return;
      if (position === pos) index = paths.length;
      paths.push(node.attrs.storagePath);
    });
    return index < 0 ? null : { index, paths, documentRevision, content: moveContent() };
  },
  lockForAudioMove(expectedGeneration, owner) {
    if (generation !== expectedGeneration || awaitingLoadAcknowledgement || moveLock ||
        editor.view.composing || !loadedContent || !owner) return null;
    moveLock = owner;
    editor.setEditable(false, false);
    return JSON.stringify({ loaded: loadedContent, current: moveContent(), documentRevision });
  },
  unlockAudioMove(owner) {
    if (!moveLock || moveLock !== owner) return;
    preparedAudioMove = undefined;
    moveLock = undefined;
    editor.setEditable(true, false);
  },
  prepareAudioMove(expectedGeneration, owner, index, paths, figureHTML) {
    if (!moveLock || moveLock !== owner || expectedGeneration !== generation) return false;
    const entries = audioOccurrences(editor.state.doc);
    if (paths.length !== entries.length || paths.some((path, i) => path !== entries[i].node.attrs.storagePath)) return false;
    if (index !== null) {
      const entry = entries[index];
      if (!entry) return false;
      preparedAudioMove = { entry };
    } else {
      const holder = document.createElement("div");
      holder.innerHTML = figureHTML;
      const figure = holder.firstElementChild;
      if (!figure?.matches("figure.nn-audio-embed[data-nn-storage-path]")) return false;
      tagOriginalAudio(figure, figureHTML);
      const parsed = ProseMirrorDOMParser.fromSchema(editor.schema).parse(holder);
      if (parsed.childCount !== 1 || parsed.firstChild.type.name !== "noteAudio") return false;
      preparedAudioMove = { card: parsed.firstChild };
    }
    return makeAudioMovePatch() !== null;
  },
  finishAudioMove(expectedGeneration, nextGeneration, owner) {
    if (!moveLock || moveLock !== owner || generation !== expectedGeneration ||
        nextGeneration <= generation || !preparedAudioMove) return null;
    const patch = makeAudioMovePatch();
    if (!patch) return null;
    const { tr, key } = patch;
    protectedAudio.add(key);
    withoutPostingNoteChanges(() => editor.view.dispatch(closeHistory(tr)
      .setMeta(AudioMoveLock.name, true).setMeta("addToHistory", false)));
    generation = nextGeneration;
    setAudioGeneration(generation);
    loadedContent = moveContent();
    return JSON.stringify(loadedContent);
  },
  setHTML(html) {
    withoutPostingNoteChanges(() => {
      editor.commands.setContent(html && String(html).trim() ? html : "<p></p>", {
        emitUpdate: false,
      });
    });
  },
  setAudioMetadata,
  setAudioPlayback,
  setNote(title, html, dateHeading, nextGeneration = generation + 1, figures = null, awaitAcknowledgement = false) {
    if (nextGeneration <= generation) return null;
    moveLock = undefined;
    preparedAudioMove = undefined;
    awaitingLoadAcknowledgement = false;
    generation = nextGeneration;
    if (typeof dateHeading === "string") withoutPostingNoteChanges(() => showDate(dateHeading));
    loadNote(title, html, figures);
    loadedContent = moveContent();
    setAudioGeneration(generation);
    awaitingLoadAcknowledgement = awaitAcknowledgement;
    editor.setEditable(!awaitingLoadAcknowledgement, false);
    return JSON.stringify(loadedContent);
  },
  acknowledgeLoad(expectedGeneration) {
    if (generation !== expectedGeneration || !awaitingLoadAcknowledgement) return false;
    awaitingLoadAcknowledgement = false;
    editor.setEditable(true, false);
    return true;
  },
  focusStart() {
    editor.commands.focus("start");
  },
  undo() {
    return editor.chain().focus().undo().run();
  },
  redo() {
    return editor.chain().focus().redo().run();
  },
  getHTML() {
    return bodyHTML();
  },
  getTitle() {
    return titleText();
  },
  insertText(text) {
    editor.chain().focus("start").insertContent(text).run();
  },
  insertHTML(html) {
    editor.chain().focus().insertContent(String(html || "")).run();
  },
  insertAudio(payload, shouldFocus = true) {
    const attrs = newAudioAttributes(payload);
    if (!attrs) return false;
    if (shouldFocus) editor.commands.focus();
    return dispatchIfAny(insertAudioTransaction(editor.state, attrs));
  },
  describeAudio(storagePath, sizeBytes) {
    const size = typeof sizeBytes === "number" ? sizeBytes : Number.parseInt(sizeBytes, 10);
    return dispatchIfAny(describeAudioTransaction(editor.state, String(storagePath ?? ""), size));
  },
  renameAudio(storagePath, fileName) {
    const name = String(fileName ?? "").trim();
    if (!name) return false;
    return dispatchIfAny(renameAudioTransaction(editor.state, String(storagePath ?? ""), name));
  },
  removeAudio(storagePath) {
    return dispatchIfAny(removeAudioTransaction(editor.state, String(storagePath ?? "")));
  },
  insertTranscript(storagePath, paragraphs) {
    return dispatchIfAny(insertTranscriptTransaction(editor.state, String(storagePath ?? ""), paragraphs));
  },
  format(command) {
    runCommand(String(command || ""));
  },
  rememberSelection() {
    rememberSelection();
  },
  selectAll() {
    editor.chain().focus().selectAll().run();
  },
  selectText(text) {
    return selectText(text);
  },
  find(query) {
    return setFindQuery(query);
  },
  findNext() {
    return moveFind(1);
  },
  findPrevious() {
    return moveFind(-1);
  },
  replaceCurrent(text) {
    return replaceCurrentFind(text);
  },
  replaceAll(text) {
    return replaceEveryFind(text);
  },
  clearFind() {
    clearFindHighlights();
  },
  selectionText() {
    const { from, to } = editor.state.selection;
    return editor.state.doc.textBetween(from, to, "\n");
  },
  formatState() {
    return JSON.stringify(formatState());
  },
};

const fontsReady = document.fonts?.ready ?? Promise.resolve();
fontsReady.then(() => {
  window.notesEditorReady = true;
});
