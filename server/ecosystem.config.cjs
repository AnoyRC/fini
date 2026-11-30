// PM2's settings for the fini server in production. See README.md, "Deploy
// with PM2". Secrets are not kept here: the server reads them from
// .env.local in this folder, and these values only add to them.
module.exports = {
  apps: [
    {
      name: "fini-api",
      cwd: __dirname,
      script: "dist/index.js",
      // One copy only. The retention job and the request limiter live inside
      // the process, so two copies would run the job twice and count
      // requests separately.
      exec_mode: "fork",
      instances: 1,
      env: {
        NODE_ENV: "production",
        PORT: "7080",
      },
      // The server finishes open requests and closes the database within
      // 10 seconds of SIGTERM; give it a little longer before PM2 forces it.
      kill_timeout: 12000,
      // A crash loop backs off instead of restarting hundreds of times.
      exp_backoff_restart_delay: 1000,
      max_memory_restart: "400M",
      time: true,
      merge_logs: true,
    },
  ],
};
