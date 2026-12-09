import { createContentAPI } from "./content-api.mjs";
import { createPublisher } from "./publisher.mjs";
import { connectX, createXPost, refreshX, uploadXImage } from "./x-api.mjs";

const alarmName = "publish-next-draft";
const storageKey = "publisher";
const redirectUrl = chrome.identity.getRedirectURL("x");
const worker = createPublisher({
  redirectUrl,
  async read() {
    return (await chrome.storage.local.get(storageKey))[storageKey];
  },
  async write(state) {
    await chrome.storage.local.set({ [storageKey]: state });
  },
  async schedule(minutes, replace) {
    if (!replace && (await chrome.alarms.get(alarmName))?.periodInMinutes === minutes) return;
    await chrome.alarms.create(alarmName, { delayInMinutes: minutes, periodInMinutes: minutes });
  },
  cancel: () => chrome.alarms.clear(alarmName),
  content: createContentAPI(),
  x: {
    connect: clientId => connectX({
      clientId, redirectUri: redirectUrl,
      launchAuth: url => chrome.identity.launchWebAuthFlow({ url, interactive: true }),
    }),
    refresh: refreshX,
    uploadImage: uploadXImage,
    createPost: createXPost,
  },
});

const uiActions = new Set([
  "getState", "setConnection", "connectX", "start", "pause", "runNow",
  "resolveAttempt", "syncShared", "disconnectX",
]);

chrome.runtime.onMessage.addListener((message, sender, reply) => {
  if (sender.id !== chrome.runtime.id || !sender.url?.startsWith(chrome.runtime.getURL("")) ||
      !uiActions.has(message?.action)) return false;
  worker.dispatch(message).then(
    data => reply({ ok: true, data }),
    error => reply({ ok: false, error: error.message || "The publisher could not complete the action." }),
  );
  return true;
});

chrome.alarms.onAlarm.addListener(alarm => {
  if (alarm.name === alarmName) dispatchBackground("alarm");
});
chrome.runtime.onStartup.addListener(() => dispatchBackground("restore"));
dispatchBackground("restore");

function dispatchBackground(action) {
  worker.dispatch({ action }).catch(() => console.warn("Content Manager could not update the publisher."));
}
