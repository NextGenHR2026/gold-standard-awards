# Gold Standard Awards

A year-end awards night for a team: private nominations, anonymous voting, a dramatic big-screen reveal and printable certificates.

- `index.html` is the whole front end (no build step). It talks to Supabase from the browser.
- `supabase/schema.sql` creates the tables, row-level security and RPCs (all prefixed `aw_`).
- `supabase/functions/ai` is an optional Edge Function for AI category ideas and citations.

## How it works

- **Host:** signs in with email, creates an event, shares `https://<site>/?e=CODE`.
- **Team:** opens the link, is signed in anonymously (no account), and picks their name.
- **Anonymity:** ballots are stored with no user id and no timestamp. A separate `aw_voted` row stops double voting. Voting and nominating go through RPCs that enforce "never yourself" on the server.
- **Reveal gating:** people only receive results for awards the host has already revealed.

## Set up your own copy

1. Create a Supabase project and run `supabase/schema.sql` in the SQL editor.
2. Authentication → Providers: enable **Anonymous sign-ins**. For quick host sign-up, turn off "Confirm email".
3. Put your project URL and publishable key in `SB_URL` and `SB_KEY` near the top of the script in `index.html`. The publishable key is meant to be public; never put a secret key in this repo.
4. Host the folder on any static host (GitHub Pages works).
5. Optional AI: `supabase secrets set ANTHROPIC_API_KEY=...` then `supabase functions deploy ai`.

## Certificates

The certificate button downloads a small HTML file that opens the print dialog; choose "Save as PDF".
