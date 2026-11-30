#ifndef LEVIATHAN_H
#define LEVIATHAN_H

/// Calls the Rust core. Returns a JSON string {"ok": ...} or {"error": "..."}.
/// The result must be released with lev_free.
char *lev_call(const char *method, const char *params_json);
void lev_free(char *ptr);

#endif
