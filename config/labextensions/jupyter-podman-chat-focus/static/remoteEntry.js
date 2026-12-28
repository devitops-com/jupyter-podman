// jupyter-podman-chat-focus: the keyboard stays in the chat when the agent opens or runs a notebook.
//
// The agent's tools run JupyterLab commands in the browser, and those move the focus into the notebook, in command
// mode: what the researcher goes on typing to the agent becomes notebook shortcuts there ("a" adds a cell, "dd"
// deletes one). So a focus that goes from the chat to the notebooks without a click or a shortcut of the researcher
// goes back at once, before the next key. The notebook still comes to the front.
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

  function activate() {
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

  const plugin = { id: `${NAME}:plugin`, description: 'Keeps the keyboard in the chat.', autoStart: true, activate };
  window._JUPYTERLAB = window._JUPYTERLAB || {};
  window._JUPYTERLAB[NAME] = {
    init: () => undefined,
    get: async () => () => ({ __esModule: true, default: plugin })
  };
})();
