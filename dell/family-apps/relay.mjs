// The only way from T3 to the apps container. The two share no network, because every app listens on a port of its own,
// and T3 could open those ports without sign-in or approval. This passes on the port for commands and nothing else.
import dns from 'node:dns/promises';
import net from 'node:net';

const PORT = Number(process.env.APPS_API_PORT ?? 9000);
// Only in the network with T3, so that apps cannot send commands through here.
const { address } = await dns.lookup(process.env.RELAY_HOST, 4);

net.createServer({ allowHalfOpen: true }, client => {
  const server = net.connect({ port: PORT, host: process.env.APPS_API_HOST, allowHalfOpen: true });
  for (const [from, to] of [[client, server], [server, client]]) {
    from.on('error', () => to.destroy()).on('close', () => to.destroySoon()).pipe(to);
  }
}).listen(PORT, address, () => console.log(`Passing on commands from ${address}`));
