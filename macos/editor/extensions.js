import { Extension, Mark, Node, mergeAttributes } from "@tiptap/core";
import { Plugin, PluginKey } from "@tiptap/pm/state";
import { Decoration, DecorationSet } from "@tiptap/pm/view";
import { BulletList } from "@tiptap/extension-bullet-list";
import { Paragraph } from "@tiptap/extension-paragraph";
import { Placeholder } from "@tiptap/extension-placeholder";
import { TaskItem } from "@tiptap/extension-task-item";
import { TaskList } from "@tiptap/extension-task-list";
import { Color, TextStyle } from "@tiptap/extension-text-style";
import { TableKit } from "@tiptap/extension-table";
import { StarterKit } from "@tiptap/starter-kit";

import { audioDate, audioDuration, audioLabel, phoneAudioPreviewText } from "./audioCard.js";

const blockChild = new Set([
  "P",
  "DIV",
  "UL",
  "OL",
  "LI",
  "BLOCKQUOTE",
  "PRE",
  "H1",
  "H2",
  "H3",
  "H4",
  "H5",
  "H6",
  "TABLE",
  "HR",
  "FIGURE",
  "SECTION",
  "ARTICLE",
  "ASIDE",
  "HEADER",
  "FOOTER",
  "NAV",
  "MAIN",
  "FORM",
  "FIELDSET",
  "ADDRESS",
  "DL",
  "DT",
  "DD",
]);

export const noteDateKey = new PluginKey("noteDate");
export const noteFindKey = new PluginKey("noteFind");

function escapeFindTerm(value) {
  return String(value).replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
}

function findMatches(doc, query) {
  const needle = String(query || "");
  if (!needle) return [];
  const expression = new RegExp(escapeFindTerm(needle), "giu");
  const ranges = [];
  doc.descendants((node, pos) => {
    if (!node.isText || !node.text) return;
    expression.lastIndex = 0;
    let match = expression.exec(node.text);
    while (match) {
      const length = match[0].length;
      if (length > 0) {
        ranges.push({ from: pos + match.index, to: pos + match.index + length });
      }
      if (expression.lastIndex === match.index) expression.lastIndex += 1;
      match = expression.exec(node.text);
    }
  });
  return ranges;
}

function matchClientRects(view, from, to) {
  try {
    const start = view.domAtPos(from);
    const end = view.domAtPos(to);
    const range = document.createRange();
    range.setStart(start.node, start.offset);
    range.setEnd(end.node, end.offset);
    return Array.from(range.getClientRects());
  } catch {
    return [];
  }
}

// Real rectangles over the note. Inline box-shadows get clipped, so the sides disappear.
class FindBoxes {
  constructor(view) {
    this.view = view;
    this.signature = "";
    this.layer = document.createElement("div");
    this.layer.className = "find-highlights";
    this.parent = view.dom.parentElement;
    this.parent?.appendChild(this.layer);
    this.paint = this.paint.bind(this);
    this.observer = new ResizeObserver(this.paint);
    this.observer.observe(view.dom);
    document.addEventListener("scroll", this.paint, true);
    this.paint();
  }

  update() {
    this.paint();
  }

  paint() {
    if (!this.layer.isConnected) return;
    const found = noteFindKey.getState(this.view.state);
    const origin = this.layer.getBoundingClientRect();
    const boxes = [];
    const padX = 2;
    const padY = 1;
    if (found?.matches.length) {
      found.matches.forEach((match, index) => {
        const current = index === found.index && found.index >= 0;
        for (const rect of matchClientRects(this.view, match.from, match.to)) {
          if (rect.width < 0.5 || rect.height < 0.5) continue;
          const box = document.createElement("div");
          box.className = current ? "find-highlight find-highlight-current" : "find-highlight";
          const left = rect.left - origin.left - padX;
          const top = rect.top - origin.top - padY;
          const width = rect.width + padX * 2;
          const height = rect.height + padY * 2;
          box.style.left = `${left}px`;
          box.style.top = `${top}px`;
          box.style.width = `${width}px`;
          box.style.height = `${height}px`;
          boxes.push(box);
        }
      });
    }
    const signature = boxes.map((box) => `${box.className}:${box.style.cssText}`).join(";");
    if (signature === this.signature) return;
    this.signature = signature;
    this.layer.replaceChildren(...boxes);
  }

  destroy() {
    this.observer.disconnect();
    document.removeEventListener("scroll", this.paint, true);
    this.layer.remove();
  }
}

const NoteFind = Extension.create({
  name: "noteFind",
  addProseMirrorPlugins() {
    return [
      new Plugin({
        key: noteFindKey,
        view(editorView) {
          return new FindBoxes(editorView);
        },
        state: {
          init: () => ({ query: "", index: -1, matches: [] }),
          apply(transaction, value) {
            const meta = transaction.getMeta(noteFindKey);
            if (meta && meta.clear) return { query: "", index: -1, matches: [] };
            let query = value.query;
            let index = value.index;
            if (meta && typeof meta.query === "string") {
              query = meta.query;
              index = -1;
            }
            if (meta && Number.isInteger(meta.index)) index = meta.index;
            const matches = findMatches(transaction.doc, query);
            if (!matches.length || index < 0) index = -1;
            else index = ((index % matches.length) + matches.length) % matches.length;
            return { query, index, matches };
          },
        },
        props: {
          decorations(state) {
            const found = noteFindKey.getState(state);
            if (!found || !found.matches.length) return DecorationSet.empty;
            const marks = found.matches.map((match, index) =>
              Decoration.inline(match.from, match.to, {
                class: index === found.index && found.index >= 0 ? "find-match find-match-current" : "find-match",
              })
            );
            return DecorationSet.create(state.doc, marks);
          },
        },
      }),
    ];
  },
});

const NoteDate = Extension.create({
  name: "noteDate",
  addProseMirrorPlugins() {
    return [
      new Plugin({
        key: noteDateKey,
        state: {
          init: () => "",
          apply(transaction, value) {
            const next = transaction.getMeta(noteDateKey);
            return typeof next === "string" ? next : value;
          },
        },
        props: {
          decorations(state) {
            const text = noteDateKey.getState(state);
            if (!text) return DecorationSet.empty;
            const widget = Decoration.widget(
              0,
              () => {
                const label = document.createElement("p");
                label.id = "note-date";
                label.className = "note-date";
                label.setAttribute("contenteditable", "false");
                label.textContent = text;
                return label;
              },
              { side: -1, ignoreSelection: true, key: text }
            );
            return DecorationSet.create(state.doc, [widget]);
          },
        },
      }),
    ];
  },
});

const NoteTitle = Node.create({
  name: "noteTitle",
  group: "block",
  content: "inline*",
  defining: true,
  addAttributes() {
    return {
      isNoteTitle: { default: false, rendered: false },
      isHeading: { default: false, rendered: false },
    };
  },
  parseHTML() {
    // Parse title styling before the generic paragraph rule without making Title
    // the schema's default block. HTML carries styling, not title designation.
    return [
      { tag: "p[data-note-title]", priority: 60 },
      { tag: "p.note-title", priority: 60 },
    ];
  },
  renderHTML({ node, HTMLAttributes }) {
    if (node.attrs.isHeading) return ["h2", HTMLAttributes, 0];
    return ["p", mergeAttributes(HTMLAttributes, { class: "note-title", "data-note-title": "true" }), 0];
  },
});

const ParagraphWithDiv = Paragraph.extend({
  priority: 1000,
  addAttributes() {
    return {
      ...this.parent?.(),
      transcriptFor: {
        default: null,
        parseHTML: (element) => element.getAttribute("data-nn-transcript-for"),
        renderHTML: (attributes) => {
          if (!attributes.transcriptFor) {
            return {};
          }
          return { "data-nn-transcript-for": attributes.transcriptFor };
        },
      },
    };
  },
  parseHTML() {
    return [
      { tag: "p" },
      {
        tag: "div",
        getAttrs: (element) => {
          const children = [...element.children];
          const hasBlock = children.some((child) => blockChild.has(child.tagName));
          if (hasBlock) {
            return false;
          }
          return {};
        },
      },
    ];
  },
});

const noteAudio = Node.create({
  name: "noteAudio",
  group: "block",
  atom: true,
  draggable: true,
  selectable: true,
  addAttributes() {
    return {
      editorAudioID: {
        default: null,
        parseHTML: (element) => element.getAttribute("data-nn-editor-audio-id"),
        renderHTML: ({ editorAudioID }) => editorAudioID ? { "data-nn-editor-audio-id": editorAudioID } : {},
      },
      storagePath: {
        default: null,
        parseHTML: (element) => element.getAttribute("data-nn-storage-path"),
        renderHTML: (attrs) =>
          attrs.storagePath ? { "data-nn-storage-path": attrs.storagePath } : {},
      },
      fileName: {
        default: "",
        parseHTML: (element) => element.getAttribute("data-nn-file-name") ?? "",
        renderHTML: (attrs) => (attrs.fileName ? { "data-nn-file-name": attrs.fileName } : {}),
      },
      mimeType: {
        default: "",
        parseHTML: (element) => element.getAttribute("data-nn-mime-type") ?? "",
        renderHTML: (attrs) => (attrs.mimeType ? { "data-nn-mime-type": attrs.mimeType } : {}),
      },
      sizeBytes: {
        default: null,
        parseHTML: (element) => {
          const value = element.getAttribute("data-nn-size-bytes");
          if (value == null || value === "") {
            return null;
          }
          const parsed = Number.parseInt(value, 10);
          return Number.isFinite(parsed) ? parsed : null;
        },
        renderHTML: (attrs) =>
          attrs.sizeBytes != null ? { "data-nn-size-bytes": String(attrs.sizeBytes) } : {},
      },
      uploadedAt: {
        default: "",
        parseHTML: (element) => element.getAttribute("data-nn-uploaded-at") ?? "",
        renderHTML: (attrs) =>
          attrs.uploadedAt ? { "data-nn-uploaded-at": attrs.uploadedAt } : {},
      },
    };
  },
  parseHTML() {
    return [
      {
        tag: "figure.nn-audio-embed",
        getAttrs: (element) => (element.getAttribute("data-nn-storage-path") ? {} : false),
      },
    ];
  },
  renderHTML({ node, HTMLAttributes }) {
    const label = audioLabel(node.attrs);
    return [
      "figure",
      mergeAttributes(HTMLAttributes, { class: "nn-audio-embed" }),
      ["figcaption", { class: "nn-audio-caption" }, label],
    ];
  },
  addNodeView() {
    return ({ node, getPos }) => {
      let current = node;
      const figure = document.createElement("figure");
      figure.className = "nn-audio-embed nn-audio-card";
      figure.setAttribute("contenteditable", "false");
      figure.setAttribute("role", "group");
      const path = node.attrs.storagePath || "";
      if (path) figure.setAttribute("data-nn-storage-path", path);

      const info = document.createElement("div");
      info.className = "nn-audio-info";
      const name = document.createElement("div");
      name.className = "nn-audio-name";
      const date = document.createElement("div");
      date.className = "nn-audio-date";
      const meta = document.createElement("div");
      meta.className = "nn-audio-meta";
      meta.textContent = "Audio";
      info.append(name, date, meta);

      const play = document.createElement("button");
      play.type = "button";
      play.className = "nn-audio-play";
      for (const [action, label] of [["play", "▶\u2009Play"], ["pause", "❚❚\u2009Pause"]]) {
        const text = document.createElement("span");
        text.className = `nn-audio-${action}-label`;
        text.setAttribute("aria-hidden", "true");
        text.textContent = label;
        play.append(text);
      }
      for (const [className, label] of [
        ["nn-audio-live-pause-label", "Pause"],
        ["nn-audio-live-resume-label", "Resume"],
      ]) {
        const text = document.createElement("span");
        text.className = className;
        text.setAttribute("aria-hidden", "true");
        text.textContent = label;
        play.append(text);
      }

      function skipButton(delta, label) {
        const button = document.createElement("button");
        button.type = "button";
        button.className = "nn-audio-skip";
        button.setAttribute("aria-label", label);
        const text = document.createElement("span");
        text.textContent = "15";
        button.append(text);
        button.addEventListener("click", (event) => {
          event.preventDefault();
          event.stopPropagation();
          const handler = window.webkit?.messageHandlers?.audioSkip;
          if (!handler || !path) return;
          handler.postMessage(JSON.stringify({
            generation: audioGeneration,
            storagePath: path,
            fileName: audioLabel(current.attrs),
            uploadedAt: current.attrs.uploadedAt || "",
            delta,
          }));
        });
        return button;
      }

      const stop = document.createElement("button");
      stop.type = "button";
      stop.className = "nn-audio-stop";
      stop.setAttribute("aria-label", "Stop");
      const stopMark = document.createElement("span");
      stopMark.setAttribute("aria-hidden", "true");
      stop.append(stopMark);
      stop.addEventListener("click", (event) => {
        event.preventDefault();
        event.stopPropagation();
        postLive("stop");
      });

      const transport = document.createElement("div");
      transport.className = "nn-audio-transport";
      transport.append(skipButton(-15, "Back 15 Seconds"), stop, play, skipButton(15, "Forward 15 Seconds"));

      let metadata;
      function audioClock(seconds) {
        const whole = Math.max(0, Math.floor(Number(seconds) || 0));
        const minutes = Math.floor(whole / 60);
        const secs = whole % 60;
        if (minutes >= 60) {
          return `${Math.floor(minutes / 60)}:${String(minutes % 60).padStart(2, "0")}:${String(secs).padStart(2, "0")}`;
        }
        return `${String(minutes).padStart(2, "0")}:${String(secs).padStart(2, "0")}`;
      }

      function liveActivity() {
        if (document.documentElement.dataset.phoneNotes !== "1") return null;
        const activity = metadata?.activity;
        return activity === "recording" || activity === "paused" ? activity : null;
      }

      function showPlayState() {
        const phone = document.documentElement.dataset.phoneNotes === "1";
        const active = Boolean(metadata && metadata.key === audioPlayback?.key);
        // Phone transport follows the file Play opened. Metadata for a recording has no
        // playback key, and requiring that key removed nn-audio-expanded after every Play.
        const showsThisCard = phone ? phoneTransportKey === path : active;
        const playing = showsThisCard && Boolean(audioPlayback?.isPlaying);
        const duration = (showsThisCard && audioPlayback?.duration) || metadata?.duration;
        const activity = liveActivity();
        const label = activity === "recording" ? "Pause" : activity === "paused" ? "Resume" : (playing ? "Pause" : "Play");
        if (play.getAttribute("aria-label") !== label) play.setAttribute("aria-label", label);
        const missing = Boolean(metadata?.missing) && !activity;
        if (play.disabled !== missing) play.disabled = missing;
        const expanded = phone && showsThisCard && !activity;
        figure.classList.toggle("nn-audio-recording", activity === "recording");
        figure.classList.toggle("nn-audio-paused", activity === "paused");
        figure.classList.toggle("nn-audio-expanded", expanded);
        transport.classList.toggle("nn-audio-expanded", expanded);
        const details = activity
          ? audioClock(metadata?.duration)
          : expanded
            ? `${audioClock(audioPlayback.elapsed)} / ${audioClock(duration)}`
            : (duration
              ? `Audio · ${!phone && active ? `${audioDuration(audioPlayback.elapsed)} / ` : ""}${audioDuration(duration)}`
              : "Audio");
        if (meta.textContent !== details) meta.textContent = details;
      }

      function receiveMetadata(event) {
        if (event.detail.path !== path) return;
        metadata = event.detail;
        showPlayState();
        showPreview();
      }

      const preview = document.createElement("div");
      preview.className = "nn-audio-preview";
      preview.hidden = true;
      const previewLabel = document.createElement("div");
      previewLabel.className = "nn-audio-preview-label";
      previewLabel.textContent = "Preview";
      const previewLine = document.createElement("div");
      previewLine.className = "nn-audio-preview-line";
      const previewMark = document.createElement("span");
      previewMark.className = "nn-audio-preview-mark";
      previewMark.setAttribute("aria-hidden", "true");
      const previewText = document.createElement("span");
      previewText.className = "nn-audio-preview-text";
      previewLine.append(previewMark, previewText);
      preview.append(previewLabel, previewLine);

      function showPreview() {
        const phone = document.documentElement.dataset.phoneNotes === "1";
        const text = phone ? phoneAudioPreviewText(metadata?.preview) : "";
        preview.hidden = !text;
        previewText.textContent = text;
        figure.classList.toggle("nn-audio-has-preview", Boolean(text));
      }

      function postAudioMessage(name) {
        const handler = window.webkit?.messageHandlers?.[name];
        if (!handler || !path) return;
        handler.postMessage(JSON.stringify({
          generation: audioGeneration,
          storagePath: path,
          fileName: audioLabel(current.attrs),
          uploadedAt: current.attrs.uploadedAt || "",
        }));
      }

      function postLive(command) {
        const handler = window.webkit?.messageHandlers?.audioLive;
        if (!handler || !path) return;
        handler.postMessage(JSON.stringify({
          generation: audioGeneration,
          storagePath: path,
          fileName: audioLabel(current.attrs),
          uploadedAt: current.attrs.uploadedAt || "",
          command,
        }));
      }

      function showAttrs(attrs) {
        const label = audioLabel(attrs);
        name.textContent = label;
        figure.setAttribute("aria-label", label);
        date.textContent = audioDate(attrs.uploadedAt);
        date.hidden = !date.textContent;
      }

      document.addEventListener("notes-audio-playback", showPlayState);
      document.addEventListener("notes-audio-metadata", receiveMetadata);
      let mounted = true;
      let requestedGeneration;
      function requestMetadata() {
        if (!mounted || requestedGeneration === audioGeneration) return;
        requestedGeneration = audioGeneration;
        postAudioMessage("audioMetadata");
      }
      document.addEventListener("notes-audio-generation", requestMetadata);
      queueMicrotask(requestMetadata);
      play.addEventListener("click", (event) => {
        event.preventDefault();
        event.stopPropagation();
        const activity = liveActivity();
        if (activity === "recording") {
          postLive("pause");
          return;
        }
        if (activity === "paused") {
          postLive("resume");
          return;
        }
        postAudioMessage("audioToggle");
      });
      figure.addEventListener("pointerdown", () => {
        document.documentElement.dataset.audioCardTouch = "1";
      });
      figure.addEventListener("pointerup", () => {
        window.setTimeout(() => {
          delete document.documentElement.dataset.audioCardTouch;
        }, 400);
      });
      figure.addEventListener("pointercancel", () => {
        delete document.documentElement.dataset.audioCardTouch;
      });
      figure.addEventListener("click", (event) => {
        if (event.target instanceof Element && event.target.closest("button")) return;
        event.preventDefault();
        event.stopPropagation();
        postAudioMessage("audioSelected");
      });

      figure.addEventListener("contextmenu", (event) => {
        const handler = window.webkit?.messageHandlers?.moveAudioMenu;
        const position = getPos();
        const selection = window.notesEditor?.audioMoveSelection(position);
        if (!handler || !selection) return;
        event.preventDefault();
        event.stopPropagation();
        handler.postMessage(JSON.stringify({ generation: audioGeneration, selection }));
      });

      showAttrs(node.attrs);
      showPlayState();
      showPreview();
      const body = document.createElement("div");
      body.className = "nn-audio-body";
      body.append(info, transport);
      figure.append(body, preview);
      return {
        dom: figure,
        update(updated) {
          if (updated.type.name !== "noteAudio") return false;
          if (updated.attrs.storagePath !== current.attrs.storagePath) return false;
          current = updated;
          showAttrs(updated.attrs);
          showPlayState();
          return true;
        },
        ignoreMutation() {
          return true;
        },
        stopEvent(event) {
          if (document.documentElement.dataset.phoneNotes === "1") return true;
          const target = event.target;
          return target instanceof Element && Boolean(target.closest(".nn-audio-play, .nn-audio-skip, .nn-audio-stop"));
        },
        destroy() {
          mounted = false;
          document.removeEventListener("notes-audio-generation", requestMetadata);
          document.removeEventListener("notes-audio-playback", showPlayState);
          document.removeEventListener("notes-audio-metadata", receiveMetadata);
        },
      };
    };
  },
});

let audioGeneration = 0;
let audioPlayback;
// Storage path of the phone card whose skip controls stay visible. Cleared only by an explicit hide.
let phoneTransportKey = null;

export function setAudioGeneration(generation) {
  audioGeneration = generation;
  document.dispatchEvent(new Event("notes-audio-generation"));
}

export function setAudioPlayback(state) {
  audioPlayback = state;
  if (state && Object.prototype.hasOwnProperty.call(state, "showsTransport")) {
    phoneTransportKey = state.showsTransport ? state.key || null : null;
  }
  document.dispatchEvent(new Event("notes-audio-playback"));
}

export function setAudioMetadata(metadata, generation) {
  if (generation !== audioGeneration) return;
  document.dispatchEvent(new CustomEvent("notes-audio-metadata", { detail: metadata }));
}

const StandardBulletList = BulletList.extend({
  parseHTML() {
    return [
      {
        tag: "ul",
        getAttrs: (element) => (element.getAttribute("data-list") === "dash" ? false : null),
      },
    ];
  },
});

const DashList = BulletList.extend({
  name: "dashList",
  priority: 200,
  parseHTML() {
    return [{ tag: 'ul[data-list="dash"]' }];
  },
  renderHTML({ HTMLAttributes }) {
    return [
      "ul",
      mergeAttributes(this.options.HTMLAttributes, HTMLAttributes, {
        "data-list": "dash",
        class: "dash-list",
      }),
      0,
    ];
  },
  addCommands() {
    return {
      toggleDashList:
        () =>
        ({ commands }) =>
          commands.toggleList(this.name, this.options.itemTypeName),
    };
  },
  addKeyboardShortcuts() {
    return {};
  },
  addInputRules() {
    return [];
  },
});

export const highlightColors = {
  purple: true,
  pink: true,
  orange: true,
  mint: true,
  blue: true,
};

const Highlight = Mark.create({
  name: "highlight",
  addAttributes() {
    return {
      color: {
        default: null,
        parseHTML: (element) => {
          const named = element.getAttribute("data-color");
          return named && highlightColors[named] ? named : null;
        },
        renderHTML: (attributes) => {
          if (!highlightColors[attributes.color]) {
            return {};
          }
          return { "data-color": attributes.color };
        },
      },
    };
  },
  parseHTML() {
    return [
      {
        tag: "mark",
        getAttrs: (element) => {
          const named = element.getAttribute("data-color");
          return named && highlightColors[named] ? null : false;
        },
      },
    ];
  },
  renderHTML({ HTMLAttributes }) {
    return ["mark", mergeAttributes(HTMLAttributes), 0];
  },
});

export const extensions = [
  NoteDate,
  StarterKit.configure({
    paragraph: false,
    bulletList: false,
    // Audio insertion supplies its own paragraph. Reopening a moved card must
    // keep the saved body intact when that card is the final block.
    trailingNode: { notAfter: ["noteAudio"] },
    heading: { levels: [1, 2, 3] },
    link: {
      openOnClick: false,
      autolink: true,
      HTMLAttributes: { rel: "noopener noreferrer", target: "_blank" },
    },
    codeBlock: {
      HTMLAttributes: {
        class: "nn-code-block",
      },
    },
  }),
  NoteTitle,
  ParagraphWithDiv,
  StandardBulletList,
  DashList,
  TextStyle,
  Color.configure({ types: ["textStyle"] }),
  Highlight,
  TaskList,
  TaskItem.configure({ nested: true }),
  Placeholder.configure({
    placeholder: ({ node }) => (node.type.name === "noteTitle" ? "Title" : "Write"),
  }),
  TableKit.configure({
    table: { resizable: true, cellMinWidth: 48 },
  }),
  noteAudio,
  NoteFind,
];
