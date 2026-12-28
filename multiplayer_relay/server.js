const http = require("http");
const { WebSocketServer } = require("ws");

const PORT = Number(process.env.PORT || 8765);

// Basit HTTP saglik kontrolu (Render / Railway icin)
const server = http.createServer((req, res) => {
  res.writeHead(200, { "Content-Type": "text/plain; charset=utf-8" });
  res.end("BizimDunyamiz WebSocket Relay OK\n");
});

const wss = new WebSocketServer({ server });

/** @type {Map<string, Set<import("ws").WebSocket>>} */
const rooms = new Map();

function broadcastToOthers(roomCode, sender, payloadObj) {
  const peers = rooms.get(roomCode);
  if (!peers) return;
  const raw = typeof payloadObj === "string" ? payloadObj : JSON.stringify(payloadObj);
  for (const client of peers) {
    if (client !== sender && client.readyState === 1) {
      client.send(raw);
    }
  }
}

function leaveCurrentRoom(ws) {
  const roomCode = ws._roomCode;
  if (!roomCode) return;
  const peers = rooms.get(roomCode);
  if (peers) {
    peers.delete(ws);
    broadcastToOthers(roomCode, ws, { type: "peer_left", role: ws._role || "" });
    if (peers.size === 0) {
      rooms.delete(roomCode);
    }
  }
  ws._roomCode = null;
}

wss.on("connection", (ws) => {
  ws._roomCode = null;
  ws._role = "";

  ws.on("message", (data) => {
    let msg;
    const text = data.toString("utf8");
    try {
      msg = JSON.parse(text);
    } catch {
      return;
    }
    if (!msg || typeof msg !== "object") return;

    if (msg.type === "join") {
      leaveCurrentRoom(ws);
      const roomCode = String(msg.room || "ESK26").trim().toUpperCase().slice(0, 24) || "ESK26";
      const role = String(msg.role || "ben");
      if (!rooms.has(roomCode)) {
        rooms.set(roomCode, new Set());
      }
      const peers = rooms.get(roomCode);
      peers.add(ws);
      ws._roomCode = roomCode;
      ws._role = role;

      const othersCount = Math.max(0, peers.size - 1);
      if (ws.readyState === 1) {
        ws.send(JSON.stringify({ type: "joined", room: roomCode, peers: othersCount }));
      }
      broadcastToOthers(roomCode, ws, { type: "peer_joined", role });
      return;
    }

    if (ws._roomCode) {
      broadcastToOthers(ws._roomCode, ws, text);
    }
  });

  ws.on("close", () => leaveCurrentRoom(ws));
  ws.on("error", () => leaveCurrentRoom(ws));
});

server.listen(PORT, () => {
  console.log(`[Relay] BizimDunyamiz WebSocket sunucusu hazir: ws://0.0.0.0:${PORT}`);
});
