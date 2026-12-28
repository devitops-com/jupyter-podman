// pi-acp runs on the Bun inside Pi's own program (image/pi-acp/pi-acp.sh sets BUN_BE_BUN). The pi that it starts has to
// be Pi again.
delete process.env.BUN_BE_BUN;
await import("pi-acp/dist/index.js");
