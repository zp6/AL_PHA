const OG_IMAGE_B64 = "__OG_IMAGE_B64__";

const HTML = `<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0" />
  <title>planyr — a weekly planner</title>
  <meta name="description" content="A simple weekly planner. Coming soon." />

  <!-- Open Graph / LinkedIn / Facebook -->
  <meta property="og:type" content="website" />
  <meta property="og:url" content="https://planyr.day" />
  <meta property="og:title" content="planyr — a weekly planner" />
  <meta property="og:description" content="A simple weekly planner for your phone. Coming soon to iOS and Android." />
  <meta property="og:image" content="https://planyr.day/og-image.png" />
  <meta property="og:image:width" content="1200" />
  <meta property="og:image:height" content="627" />
  <meta property="og:image:alt" content="planyr — a weekly planner. Coming soon." />
  <meta property="og:site_name" content="planyr" />

  <!-- Twitter -->
  <meta name="twitter:card" content="summary_large_image" />
  <meta name="twitter:title" content="planyr — a weekly planner" />
  <meta name="twitter:description" content="A simple weekly planner for your phone. Coming soon to iOS and Android." />
  <meta name="twitter:image" content="https://planyr.day/og-image.png" />

  <link rel="preconnect" href="https://fonts.googleapis.com" />
  <link rel="preconnect" href="https://fonts.gstatic.com" crossorigin />
  <link href="https://fonts.googleapis.com/css2?family=Patrick+Hand&display=swap" rel="stylesheet" />
  <style>
    :root {
      --paper: #F5F0E8;
      --paper-dim: #EDE7DA;
      --ink: #2C2520;
      --ink-soft: #6B6560;
      --accent: #5B8A72;
      --dot: #D5CCBC;
    }
    * { box-sizing: border-box; }
    html, body {
      margin: 0;
      padding: 0;
      font-family: 'Patrick Hand', system-ui, -apple-system, sans-serif;
      background-color: var(--paper);
      color: var(--ink);
      min-height: 100vh;
    }
    body {
      background-image: radial-gradient(var(--dot) 1px, transparent 1px);
      background-size: 24px 24px;
      display: flex;
      align-items: center;
      justify-content: center;
      padding: 24px;
    }
    .card {
      max-width: 560px;
      width: 100%;
      padding: 48px 40px;
      background: var(--paper);
      border: 1px solid rgba(44, 37, 32, 0.12);
      border-radius: 12px;
      box-shadow: 0 20px 50px rgba(44, 37, 32, 0.08);
      text-align: center;
    }
    h1 {
      font-size: 64px;
      margin: 0 0 8px;
      letter-spacing: -1px;
    }
    .tagline {
      font-size: 20px;
      color: var(--ink-soft);
      margin: 0 0 32px;
    }
    .grid {
      display: grid;
      grid-template-columns: repeat(7, 1fr);
      gap: 6px;
      margin: 0 auto 28px;
      max-width: 360px;
    }
    .day {
      aspect-ratio: 1;
      display: flex;
      align-items: center;
      justify-content: center;
      font-size: 14px;
      color: var(--ink-soft);
      border-bottom: 1px dashed rgba(44, 37, 32, 0.15);
    }
    .cell {
      aspect-ratio: 1;
      display: flex;
      align-items: center;
      justify-content: center;
      font-size: 24px;
      color: var(--accent);
    }
    .status {
      display: inline-block;
      padding: 8px 20px;
      background: var(--paper-dim);
      border-radius: 24px;
      font-size: 16px;
      color: var(--ink-soft);
      margin-top: 8px;
    }
    .footer {
      margin-top: 28px;
      font-size: 14px;
      color: var(--ink-soft);
    }
    @media (max-width: 480px) {
      h1 { font-size: 48px; }
      .card { padding: 32px 24px; }
    }
  </style>
</head>
<body>
  <main class="card">
    <h1>planyr</h1>
    <p class="tagline">a weekly planner</p>

    <div class="grid" aria-hidden="true">
      <div class="day">M</div><div class="day">T</div><div class="day">W</div><div class="day">T</div><div class="day">F</div><div class="day">S</div><div class="day">S</div>
      <div class="cell">&bull;</div><div class="cell">/</div><div class="cell">&#10003;</div><div class="cell">&bull;</div><div class="cell">&#9675;</div><div class="cell"></div><div class="cell"></div>
    </div>

    <span class="status">coming soon</span>

    <p class="footer">plan your week. mark your days. migrate the rest.</p>
  </main>
</body>
</html>`;

const PRIVACY_HTML = `<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0" />
  <title>planyr — privacy policy</title>
  <meta name="description" content="What planyr collects, why, where it's stored, and how to ask for it back." />
  <meta name="robots" content="noindex, nofollow" />
  <link rel="preconnect" href="https://fonts.googleapis.com" />
  <link rel="preconnect" href="https://fonts.gstatic.com" crossorigin />
  <link href="https://fonts.googleapis.com/css2?family=Patrick+Hand&display=swap" rel="stylesheet" />
  <style>
    :root {
      --paper: #F5F0E8;
      --paper-dim: #EDE7DA;
      --ink: #2C2520;
      --ink-soft: #6B6560;
      --accent: #5B8A72;
      --dot: #D5CCBC;
    }
    * { box-sizing: border-box; }
    html, body {
      margin: 0;
      padding: 0;
      font-family: 'Patrick Hand', system-ui, -apple-system, sans-serif;
      background-color: var(--paper);
      color: var(--ink);
      min-height: 100vh;
      line-height: 1.6;
    }
    body {
      background-image: radial-gradient(var(--dot) 1px, transparent 1px);
      background-size: 24px 24px;
      padding: 48px 24px;
    }
    main {
      max-width: 720px;
      margin: 0 auto;
      background-color: var(--paper);
      padding: 48px 40px;
      border-radius: 12px;
      box-shadow: 0 1px 2px rgba(0,0,0,0.04);
    }
    h1 { font-size: 2.4rem; margin: 0 0 8px; color: var(--accent); }
    h2 { font-size: 1.4rem; margin: 32px 0 8px; color: var(--ink); }
    p, li { font-size: 1.1rem; color: var(--ink); }
    .updated { color: var(--ink-soft); margin-bottom: 24px; }
    a { color: var(--accent); }
    code { background: var(--paper-dim); padding: 2px 6px; border-radius: 4px; }
    .footer { color: var(--ink-soft); margin-top: 40px; font-size: 0.95rem; }
  </style>
</head>
<body>
  <main>
    <h1>privacy policy</h1>
    <p class="updated">Last updated: 2026-05-15</p>

    <p>planyr is a weekly planner you install on your phone or computer. This page tells you what data the app touches, why, where it lives, and how to make it go away.</p>

    <h2>What we collect</h2>
    <ul>
      <li><strong>Your email address.</strong> Required for sign-up if you choose to use cloud sync. Used only to sign you in and to send you password-reset / verification emails. We don't use it for marketing.</li>
      <li><strong>Your planner content.</strong> Tasks you create, dots and checkmarks you place, notes you write, tags you define, events you import. This is the data the app exists to manage; it's stored on your device, and (if you sign in for cloud sync) also on our servers so you can use the app on multiple devices.</li>
      <li><strong>Sync metadata.</strong> A randomly-generated device ID, the last-sync timestamp per device, and an authentication token issued by Amazon Cognito after you sign in. Used to detect concurrent edits between devices and to authenticate API calls.</li>
      <li><strong>iCal calendar feeds you import.</strong> If you paste an iCal URL, we fetch it from your device and store the events on your planner. The remote calendar provider sees the fetch.</li>
    </ul>

    <p>We do <strong>not</strong> collect: location, contacts, photos, microphone audio, behavioral analytics, or any kind of advertising identifier. We don't run third-party trackers on the app or this site. If you use planyr without signing in, no data leaves your device.</p>

    <h2>Where it's stored</h2>
    <ul>
      <li><strong>On your device.</strong> Local SQLite database, encrypted at rest only as much as your OS encrypts your device storage. Authentication tokens are kept in the platform secure store (Android Keystore / iOS Keychain) where available.</li>
      <li><strong>If you sign in: Amazon Web Services, US-West-2 (Oregon).</strong> Database is Amazon RDS PostgreSQL with encryption at rest. API access uses TLS in transit. We do not transfer your data outside the United States.</li>
    </ul>

    <h2>Who has access</h2>
    <ul>
      <li><strong>You.</strong> Your device, plus any other devices you sign into.</li>
      <li><strong>The maintainer (one person).</strong> For operational reasons — debugging your sync issue if you ask for support, responding to a hard-drive failure, etc. We don't read planner content for any other reason.</li>
      <li><strong>Amazon Web Services.</strong> As our hosting provider; bound by their data-processing terms.</li>
    </ul>

    <p>We don't share data with anyone else. We don't sell it, license it, or use it to train any machine-learning model.</p>

    <h2>How long we keep it</h2>
    <p>Your data lives on our servers for as long as your account is active. When you delete your account (in-app, from Settings), we mark your data as deleted within minutes and remove it permanently within a short period after that. Database backups roll off automatically within 7 days.</p>

    <h2>How to delete your data</h2>
    <p>Open the app → Settings → Delete account. The action is immediate and irreversible. After confirmation, your account is removed from Amazon Cognito, your data is soft-deleted server-side, and the app on your device is reset to a fresh state. Backups containing your data age out within 7 days.</p>

    <p>If you used planyr without signing in, your data has never left your device. To delete it, uninstall the app.</p>

    <h2>How to export your data</h2>
    <p>From the app: overflow menu → Export Data. You get a JSON file with everything your account contains, in a format you can read or import into another tool.</p>

    <h2>Children</h2>
    <p>planyr is not directed at children under 13 and we don't knowingly collect data from anyone under 13. If you believe we have, please email us and we'll delete it.</p>

    <h2>Changes to this policy</h2>
    <p>We'll update the date at the top whenever this changes. For substantial changes that affect what we collect or how, we'll also notify signed-in users via in-app messaging before the change takes effect.</p>

    <h2>Contact</h2>
    <p>Privacy questions: <a href="mailto:bugs@planyr.day">bugs@planyr.day</a>. We're a one-person operation; expect a human reply within a few days.</p>

    <p class="footer"><a href="/">← back to planyr</a></p>
  </main>
</body>
</html>`;

const SECURITY_HEADERS = {
  "strict-transport-security": "max-age=63072000; includeSubDomains; preload",
  "x-content-type-options": "nosniff",
  "x-frame-options": "DENY",
  "referrer-policy": "strict-origin-when-cross-origin",
};

export default {
  async fetch(request) {
    const url = new URL(request.url);

    if (url.pathname === "/og-image.png") {
      const binary = atob(OG_IMAGE_B64);
      const bytes = new Uint8Array(binary.length);
      for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
      return new Response(bytes, {
        headers: {
          "content-type": "image/png",
          "cache-control": "public, max-age=86400, immutable",
          ...SECURITY_HEADERS,
        },
      });
    }

    if (url.pathname === "/privacy" || url.pathname === "/privacy/") {
      return new Response(PRIVACY_HTML, {
        headers: {
          "content-type": "text/html; charset=UTF-8",
          "cache-control": "public, max-age=300",
          // Crawlers that fetch the page anyway (link-followed) see
          // X-Robots-Tag and stop indexing. Belt-and-suspenders with
          // the robots.txt Disallow and the <meta robots> in HTML.
          "x-robots-tag": "noindex, nofollow",
          ...SECURITY_HEADERS,
        },
      });
    }

    if (url.pathname === "/robots.txt") {
      // Privacy policy is reachable for app-store reviewers (who use
      // their own user agents, not Googlebot) and for the in-app
      // link from Settings. But it's not marketing content; no need
      // for search engines to index it.
      const body = [
        "User-agent: *",
        "Disallow: /privacy",
        "",
      ].join("\n");
      return new Response(body, {
        headers: {
          "content-type": "text/plain; charset=UTF-8",
          "cache-control": "public, max-age=3600",
          ...SECURITY_HEADERS,
        },
      });
    }

    return new Response(HTML, {
      headers: {
        "content-type": "text/html; charset=UTF-8",
        "cache-control": "public, max-age=300",
        ...SECURITY_HEADERS,
      },
    });
  },
};
