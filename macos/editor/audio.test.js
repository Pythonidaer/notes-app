import assert from "node:assert/strict";
import { test } from "node:test";

import { getSchema } from "@tiptap/core";
import { EditorState, TextSelection } from "@tiptap/pm/state";

import {
  describeAudioTransaction,
  insertAudioTransaction,
  insertTranscriptTransaction,
  removeAudioTransaction,
  renameAudioTransaction,
} from "./audioCommands.js";
import {
  audioDate,
  audioDuration,
  audioLabel,
  newAudioAttributes,
  phoneAudioPreviewText,
} from "./audioCard.js";
import { extensions } from "./extensions.js";

const schema = getSchema(extensions);

function line(type, text, attrs = null) {
  return schema.nodes[type].create(attrs, text ? schema.text(text) : null);
}

function audio(storagePath, fileName = "Clip") {
  return schema.nodes.noteAudio.create({ storagePath, fileName });
}

function stateWithCaret(nodes, caretInBlock) {
  const doc = schema.nodes.doc.create(null, nodes);
  let pos = 0;
  for (let index = 0; index < caretInBlock; index += 1) pos += doc.child(index).nodeSize;
  const state = EditorState.create({ doc, schema });
  return state.apply(state.tr.setSelection(TextSelection.create(doc, pos + 1)));
}

function types(doc) {
  const names = [];
  doc.forEach((node) => names.push(node.type.name));
  return names;
}

test("a recording goes after the title instead of splitting it", () => {
  const state = stateWithCaret([line("noteTitle", "Set list"), line("paragraph", "Opener")], 0);
  const next = state.apply(insertAudioTransaction(state, { storagePath: "a.m4a", fileName: "New Recording" }));
  assert.deepEqual(types(next.doc), ["noteTitle", "noteAudio", "paragraph", "paragraph"]);
  assert.equal(next.doc.child(0).textContent, "Set list");
  assert.equal(next.selection.$from.parent, next.doc.child(2));
});

test("a recording replaces the empty line it was started on", () => {
  const state = stateWithCaret([line("noteTitle", "Set list"), line("paragraph", "")], 1);
  const next = state.apply(insertAudioTransaction(state, { storagePath: "a.m4a" }));
  assert.deepEqual(types(next.doc), ["noteTitle", "noteAudio", "paragraph"]);
});

test("describing a recording stores its size on that figure", () => {
  const state = stateWithCaret([line("noteTitle", "Set list"), line("paragraph", "")], 1);
  const inserted = state.apply(insertAudioTransaction(state, { storagePath: "a.m4a", fileName: "New Recording" }));
  const described = inserted.apply(describeAudioTransaction(inserted, "a.m4a", 1280));
  assert.equal(described.doc.child(1).attrs.sizeBytes, 1280);
  assert.equal(described.doc.child(1).attrs.fileName, "New Recording");
  assert.equal(describeAudioTransaction(inserted, "missing.m4a", 1280), null);
});

test("rename and remove touch only the matching clip", () => {
  const doc = schema.nodes.doc.create(null, [line("noteTitle", "T"), audio("a.m4a"), audio("b.m4a")]);
  const state = EditorState.create({ doc, schema });
  const renamed = state.apply(renameAudioTransaction(state, "b.m4a", "Closer"));
  assert.equal(renamed.doc.child(1).attrs.fileName, "Clip");
  assert.equal(renamed.doc.child(2).attrs.fileName, "Closer");
  const removed = renamed.apply(removeAudioTransaction(renamed, "a.m4a"));
  assert.deepEqual(types(removed.doc), ["noteTitle", "noteAudio"]);
  assert.equal(removed.doc.child(1).attrs.storagePath, "b.m4a");
  assert.equal(renameAudioTransaction(state, "missing.m4a", "x"), null);
  assert.equal(removeAudioTransaction(state, "missing.m4a"), null);
});

test("transcript paragraphs follow their clip and record it", () => {
  const doc = schema.nodes.doc.create(null, [line("noteTitle", "T"), audio("a.m4a"), line("paragraph", "After")]);
  const state = EditorState.create({ doc, schema });
  const next = state.apply(insertTranscriptTransaction(state, "a.m4a", ["First line.", "  ", "Second line."]));
  assert.deepEqual(
    [next.doc.child(2).textContent, next.doc.child(3).textContent, next.doc.child(4).textContent],
    ["First line.", "Second line.", "After"]
  );
  assert.equal(next.doc.child(2).attrs.transcriptFor, "a.m4a");
  assert.equal(next.doc.child(4).attrs.transcriptFor, null);
  assert.equal(insertTranscriptTransaction(state, "missing.m4a", ["x"]), null);
  assert.equal(insertTranscriptTransaction(state, "a.m4a", []), null);
});

test("new recording payloads must be bare managed file names", () => {
  assert.deepEqual(
    newAudioAttributes(JSON.stringify({ storagePath: "a.m4a", fileName: " Set ", sizeBytes: 10, uploadedAt: "x" })),
    { storagePath: "a.m4a", fileName: "Set", mimeType: "", sizeBytes: 10, uploadedAt: "x" }
  );
  assert.equal(newAudioAttributes({ storagePath: "../a.m4a" }), null);
  assert.equal(newAudioAttributes({ storagePath: "dir/a.m4a" }), null);
  assert.equal(newAudioAttributes({ storagePath: ".." }), null);
  assert.equal(newAudioAttributes("{not json"), null);
  assert.equal(newAudioAttributes({ storagePath: "a.m4a" }).fileName, "New Recording");
  assert.equal(newAudioAttributes({ storagePath: "a.m4a", sizeBytes: -1 }).sizeBytes, null);
});

test("card text", () => {
  assert.equal(audioLabel({ fileName: "  " }), "Audio clip");
  assert.equal(audioDuration(0), "0s");
  assert.equal(audioDuration(42.4), "42s");
  assert.equal(audioDuration(185), "3m 5s");
  assert.equal(audioDuration(3720), "1h 2m");
  assert.equal(phoneAudioPreviewText(null), "");
  assert.equal(phoneAudioPreviewText("  Just   had this thought. "), "Just had this thought.");
  assert.equal(phoneAudioPreviewText("a".repeat(180)).length, 158);
  assert.equal(audioDuration(Number.NaN), "0s");
  assert.equal(audioDate(""), "");
  assert.equal(audioDate("not a date"), "");
  assert.match(audioDate("2026-11-18T22:33:00.000Z", "en-US"), /^Nov 1[89], 2026 at \d{1,2}:\d{2}\s?[AP]M$/);
});
