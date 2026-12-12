---
title: "Users, roles and sign-in"
description: Who can do what, how the first Admin is made, and how sessions work.
---

## What it does

Everyone shares one library; a **role** decides who may change it. `Cantella.Authorization` is the one place that decides what each role may do, and every page and action asks it.

| Role | Can |
|---|---|
| **Viewer** | Browse and search; mark things *Not interested* or *Seen* for themselves; manage their own Discogs account and settings. Changes nothing in the library. |
| **Editor** | Everything a Viewer can, plus change the library: approve metadata, write tags, rename, convert, restore snapshots, search and grab downloads, retry jobs. |
| **Admin** | Everything an Editor can, plus manage users, Settings, integrations, Storage Roots and Standing Policies on/off. |

## How it works

- **First run**: until a user exists, `/setup` creates the **first Admin**, then refuses for ever. It asks for a setup code, which Cantella writes to its log (or set `SETUP_TOKEN`). Before login, only `/setup` and `/login` are open.
- **Creating users** (Admin only): username (letters, numbers, dots, dashes, underscores; unique ignoring case) and a password of at least 10 characters. The role is chosen by the caller, never read from submitted form parameters.
- **Keeping an Admin**: the last enabled Admin can't be demoted or disabled. A disabled Admin doesn't count. The check reads the stored role, not a stale copy.
- **Disable**: ends the user's sessions, blocks login, keeps their history. **Re-enabling** allows login again. **Resetting a password** ends their sessions. Deleting a session token logs it out. A session ends 30 days after logging in, or after 14 days unused.
- **Login** finds an enabled user by username (any case) and password. Disabled users and no user at all may do nothing.
- **Standing Policies** (an Admin switches them on; today there is one built in, *Fill empty fields where sources agree*): rules checked on a schedule that **propose** Tag Changes. They never write; an Editor still accepts. A Policy only proposes for empty gaps, not for fields that differ.

## Examples

- You create "sam" as a Viewer for a flatmate: they can browse and search and keep their own Seen list and Discogs collection but see no write buttons.
- You try to demote the only Admin: refused with a reason.

## Corner cases

| Case | What happens | Test |
|---|---|---|
| First run creates an Admin, then refuses | Yes | ✅ `accounts_test` |
| Username and password validation | Yes | ✅ `accounts_test` |
| Role comes from the caller, not params | Yes | ✅ `accounts_test` |
| Only Admins create users | Yes | ✅ `accounts_test` |
| Usernames unique ignoring case | Yes | ✅ `accounts_test` |
| Last Admin can't be demoted or disabled | Yes | ✅ `accounts_test` |
| Disabled Admin not counted | Yes | ✅ `accounts_test` |
| Setup without the code in the log | Refused | ✅ `user_auth_test` |
| Session unused for 14 days, or 30 days old | Ended | ✅ `security_headers_test` |
| Scripts other than Cantella's own | Blocked by the Content-Security-Policy | ✅ `security_headers_test` |
| Stored passwords and API keys | Encrypted; the database keeps only a hash of each session | ✅ `secrets_test` |
| Disable ends sessions, blocks login | Yes | ✅ `accounts_test` |
| Role matrix (Viewer/Editor/Admin) | Yes | ✅ `authorization_test` |
| Policies start off; propose, never write | Yes | ✅ `policies_test` |
| Users page in the browser | Yes | ✅ `users_live_test` |
| Five wrong passwords for a username from one address | No more tried for 15 minutes | ✅ `login_safety_test` |
| Changing your own password (**Your settings**) | Signs you out everywhere | ✅ `login_safety_test` |
| Every page asks for a login; Viewers can't open pages that change things | Yes | ✅ `route_permissions_test` |
| Single sign-on / reverse-proxy auth | Not built | ❌ |

## Tests

`accounts_test`, `authorization_test`, `login_safety_test`, `route_permissions_test`, `policies_test`, `admin/users_live_test`.

## Gaps

- No single sign-on, which matters if you put Cantella behind a proxy that already authenticates.
