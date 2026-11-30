// PM2's settings for the fini website in production. See README.md, "Deploy
// with PM2". Run `npm run build` first: this only starts the built site.
module.exports = {
  apps: [
    {
      name: "fini-web",
      cwd: __dirname,
      // Next's own command, run directly so PM2 manages the server process
      // itself rather than an npm wrapper around it.
      script: "node_modules/next/dist/bin/next",
      // Only the reverse proxy on this machine talks to it.
      args: "start --port 7081 --hostname 127.0.0.1",
      exec_mode: "fork",
      instances: 1,
      env: {
        NODE_ENV: "production",
      },
      kill_timeout: 12000,
      exp_backoff_restart_delay: 1000,
      max_memory_restart: "400M",
      time: true,
      merge_logs: true,
    },
  ],
};
