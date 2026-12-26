.pragma library

// Pure logic of Commons/SessionState.qml and of what Frostalia keeps in it.

// The saved state, or an empty one when the file is missing or broken
function parse(text) {
  try {
    const value = JSON.parse(text);
    return value && typeof value === "object" && !Array.isArray(value) ? value : {};
  } catch (e) {
    return {};
  }
}

// A copy of `state` with `key` set, or without it for null
function withValue(state, key, value) {
  const next = Object.assign({}, state);
  if (value === null || value === undefined)
    delete next[key];
  else
    next[key] = value;
  return next;
}

// Keep awake: null while off. `timeout` is in seconds, null for "until turned off".
function keepAwake(active, timeout, now) {
  if (!active)
    return null;
  return { until: timeout === null || timeout === undefined ? null : now + timeout * 1000 };
}

// Back to { timeout } for the time left, or null when it was off or ran out meanwhile
function restoreKeepAwake(saved, now) {
  if (!saved)
    return null;
  if (typeof saved.until !== "number")
    return { timeout: null };
  const left = Math.ceil((saved.until - now) / 1000);
  return left > 0 ? { timeout: left } : null;
}
