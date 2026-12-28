// jupyter-podman-chat-focus: the keyboard stays where the researcher types when the agent opens or runs a notebook.
//
// The agent's tools run JupyterLab commands in the browser, and those move the focus into the notebook, in command
// mode: what the researcher goes on typing becomes notebook shortcuts there ("a" adds a cell, "dd" deletes one).
//
// - In the chat (keepChat): a focus that goes from the chat to the notebooks without a click or a shortcut of the
//   researcher goes back at once, before the next key. The notebook still comes to the front.
// - In a cell or a text file (keepEditor): it would cover what the researcher works on, so it opens in the background.
//   And when the agent runs the notebook of that cell, the cursor goes back into the cell.
//
// Written by hand in the form JupyterLab loads a prebuilt extension in (a module federation container), because it
// needs no package of JupyterLab's: no Node.js, no build. jupyter_server_config.py says where it is.
(() => {
  const NAME = 'jupyter-podman-chat-focus';
  const CHAT = '.jp-Terminal, [id="JupyterlabChat:sidepanel"]'; // a terminal, or the chat panel of Jupyter AI
  const DOCUMENTS = '#jp-main-dock-panel';
  const OWN_MOVE_MS = 500; // a focus move this soon after a click or a shortcut is the researcher's

  const inside = (element, selector) => element instanceof Element && element.closest(selector) !== null;
  const inChat = element => inside(element, CHAT);
  const inDocuments = element => !inChat(element) && inside(element, DOCUMENTS);

  function keepChat() {
    let chat = null; // what has the keyboard in the chat, until the researcher leaves it
    let movedAt = -Infinity; // the researcher's last click or shortcut that can move the focus

    // On window: before JupyterLab's own handlers, which run the commands.
    const listen = (type, handler) => window.addEventListener(type, handler, true);

    listen('pointerdown', ({ target }) => {
      if (inChat(target)) return;
      movedAt = performance.now();
      // Not every click takes the focus along: dragging the edge of the sidebar does not.
      setTimeout(() => {
        if (!inChat(document.activeElement)) chat = null;
      });
    });

    listen('keydown', event => {
      if (inChat(event.target)) chat = event.target;
      if (inDocuments(event.target)) chat = null;
    });
    // On the way back up, just before JupyterLab looks for a shortcut. A terminal stops the keys it uses itself, like
    // Ctrl+C or Tab; one that comes by here may be a shortcut.
    document.body.addEventListener('keydown', ({ ctrlKey, altKey, metaKey, key }) => {
      if (ctrlKey || altKey || metaKey || key === 'Tab') movedAt = performance.now();
    });

    listen('focusin', ({ target }) => {
      if (inChat(target)) {
        chat = target;
      } else if (chat?.isConnected && inDocuments(target) && performance.now() - movedAt >= OWN_MOVE_MS) {
        chat.focus();
      } else {
        chat = null; // the researcher's own move, or a menu, a dialog, the file browser
      }
    });
  }

  // The agent's command, on its way to jupyterlab-commands-toolkit, which runs it. That one waits for the translator
  // before it listens, so this one hears of a command first. If that ever changes, the commands run as they came.
  const AGENT_COMMAND = 'https://events.jupyter.org/jupyterlab_command_toolkit/lab_command/v1';
  const EDITOR = `${DOCUMENTS} .cm-editor`;
  // Commands that act on the tab in front and cannot be told another one; and those of the same names that do not.
  const ON_FRONT = /^(application:close|docmanager:|fileeditor:|(file|edit|view|run|kernel)menu:|notebook:create-|toc:run-cells)/;
  const ON_NO_TAB = /:(new-untitled|save-all|create-new)/;
  const RUN_ALL = /^(notebook|runmenu):run-all/;

  function keepEditor({ commands, serviceManager, shell }) {
    // What the agent opened last, and its last notebook, until something else comes to the front. For the agent these
    // are in front, also when they are in the background: run_all_cells is two commands, "open this notebook" and "run
    // the one in front", and the one in front is the researcher's.
    let opened = null;
    let notebook = null;
    // Both by the arguments of the agent's command:
    const agentOpens = new WeakSet();
    const typedIn = new WeakMap(); // for "run all cells": where the researcher typed when it came

    const isNotebook = widget => widget?.node.matches('.jp-NotebookPanel') ?? false;
    const hasPath = args => Object.keys(args).some(key => /path/i.test(key));

    shell.currentChanged.connect((_, { newValue }) => {
      opened = null;
      if (isNotebook(newValue)) notebook = null;
    });

    commands.commandExecuted.connect((_, { args, result }) => {
      // It has just left the cell and selected the last one, all in one go: no key came in between. Other commands that
      // select a cell are left alone, because the agent's next one may count on it.
      const { cell, selections } = typedIn.get(args) ?? {};
      if (cell && !cell.isDisposed && !cell.editor.hasFocus() && inDocuments(document.activeElement)) {
        cell.editor.focus();
        cell.editor.setSelections(selections); // a text cell opens with the cursor at its start
      }
      if (!agentOpens.has(args)) return;
      const remember = widget => {
        if (!widget) return;
        const other = widget === shell.currentWidget ? null : widget;
        opened = other;
        if (isNotebook(widget)) notebook = other;
      };
      result.then(remember, () => undefined); // what did not open changes nothing; the agent gets the error
    });

    serviceManager.events.stream.connect((_, event) => {
      if (event.schema_id !== AGENT_COMMAND) return;
      const { name } = event;
      const args = event.args ?? {};
      const typing = document.hasFocus() && inside(document.activeElement, EDITOR);
      if (name === 'docmanager:open') {
        event.args = typing ? { ...args, options: { ...args.options, activate: false } } : { ...args };
        agentOpens.add(event.args);
        return;
      }
      if (ON_FRONT.test(name) && !ON_NO_TAB.test(name)) {
        const target = /^(notebook|toc):/.test(name) ? notebook : opened;
        if (target && !target.isDisposed && !hasPath(args)) {
          // Better to disturb the researcher than to close, say, their notebook. In front is what has the focus, which
          // JupyterLab gives it later, so this does it now.
          shell.activateById(target.id);
          target.processMessage({ type: 'activate-request' });
          return;
        }
      } else if (notebook && !notebook.isDisposed) {
        if (name.startsWith('notebook:')) {
          event.args = { semanticWidget: notebook.id, activate: false, ...args };
        } else if (name.startsWith('jupyterlab-ai-commands:') && !hasPath(args)) {
          event.args = { notebookPath: notebook.context.path, ...args };
        }
      }
      const cell = shell.currentWidget?.content?.activeCell;
      if (typing && RUN_ALL.test(name) && cell?.node.contains(document.activeElement)) {
        event.args = { ...event.args };
        typedIn.set(event.args, { cell, selections: cell.editor.getSelections() });
      }
    });
  }

  const plugins = [
    { id: `${NAME}:chat`, description: 'Keeps the keyboard in the chat.', autoStart: true, activate: keepChat },
    { id: `${NAME}:editor`, description: 'Keeps the keyboard in the cell.', autoStart: true, activate: keepEditor }
  ];
  window._JUPYTERLAB = window._JUPYTERLAB || {};
  window._JUPYTERLAB[NAME] = {
    init: () => undefined,
    get: async () => () => ({ __esModule: true, default: plugins })
  };
})();
