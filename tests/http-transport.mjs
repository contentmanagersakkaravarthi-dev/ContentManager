import { Agent, request as httpRequest } from "node:http";
import { spawn } from "node:child_process";

function preconnectedHttp(server, t) {
  // A restricted macOS host may permit connected IPC sockets while denying
  // bind(). Use Node's HTTP/1.1 client and server on opposite ends of the pipe.
  const relay = spawn(process.execPath, ["-e", `
    const { Socket } = require("node:net");
    const left = new Socket({ fd: 3, readable: true, writable: true });
    const right = new Socket({ fd: 4, readable: true, writable: true });
    left.pipe(right);
    right.pipe(left);
  `], { stdio: ["ignore", "ignore", "inherit", "pipe", "pipe"] });
  server.emit("connection", relay.stdio[3]);
  const agent = new Agent({ keepAlive: true, maxSockets: 1 });
  agent.createConnection = () => relay.stdio[4];
  t.after(() => {
    agent.destroy();
    relay.stdio[3].destroy();
    relay.kill();
  });
  return (path, init) => new Promise((resolve, reject) => {
    const outgoing = httpRequest("http://workspace.example.invalid" + path, {
      agent, method: init.method, headers: init.headers,
    }, async (incoming) => {
      try {
        const chunks = [];
        for await (const chunk of incoming) chunks.push(chunk);
        resolve(new Response(chunks.length ? Buffer.concat(chunks) : null, {
          status: incoming.statusCode, headers: incoming.headers,
        }));
      } catch (error) {
        reject(error);
      }
    });
    outgoing.once("error", reject);
    outgoing.end(init.body);
  });
}

export async function transportForTest(server, t) {
  try {
    await new Promise((resolve, reject) => {
      server.once("error", reject);
      server.listen(0, "127.0.0.1", resolve);
    });
  } catch (error) {
    if (!["EPERM", "EACCES"].includes(error.code)) throw error;
    t.diagnostic("TCP bind denied. Exercising HTTP/1.1 over connected local IPC sockets.");
    return preconnectedHttp(server, t);
  }
  t.after(() => new Promise(resolve => { server.close(resolve); server.closeAllConnections(); }));
  const origin = "http://127.0.0.1:" + server.address().port;
  return (path, init) => fetch(origin + path, init);
}
