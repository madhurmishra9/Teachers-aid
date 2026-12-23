# Teacher's Aid

A cross-platform app for teachers: attendance, question paper setting, AI paper
checking with a reason for every mark, Excel mark sheets, and automatic sync
between your phone and computer over Wi-Fi and Bluetooth.

One Flutter codebase runs on **Windows, macOS, Linux, Android and iOS**.

## Features

### Attendance
- Classes and student lists (type, paste a list, or import Excel / CSV).
- Daily attendance: Present / Absent / Late / Excused, "All present" in one tap.
- Attendance percentage per student (below 75% highlighted).

### Paper setting (AI)
- Enter subject, class, chapters, total marks, number of MCQ / short / long
  questions, difficulty and language. Optionally attach syllabus pages.
- Get a sectioned paper with a full answer key and part-marking criteria.
- Edit any question, print the paper or the paper + answer key as PDF.
- "Use for checking" turns the paper straight into an exam with its marking scheme.

### Paper checking (AI)
1. Create an exam (class + subject).
2. Add the question paper and answer key as photos, scans or PDF (or type the key).
   The app builds a question-by-question marking scheme you can review and edit.
3. Add answer sheets:
   - **Phone/tablet:** the camera reopens after every photo, so you can
     photograph a stack of sheets one after another.
   - **Any device:** import hundreds of photos or scanned PDFs at once
     (kept in file-name order, N pages per student).
4. **Check all**: sheets are graded in parallel (adjustable, 1–16 at a time)
   with automatic retries. Each question gets marks **and the reason** for
   them; unclear sheets are flagged "Needs review".
5. Sheets are matched to students by the name / roll number written on them.
   You can reassign a sheet or change any mark.
6. Export **marked copies** as PDF: marks and reasons written in the margin
   next to each answer, total stamped on the first page, plus a summary page.

### Excel export
- **Marks Summary** sheet: one row per student, one column per subject
  (or subjects in rows, students in columns), with Total, Max and Percentage.
  Several subjects/exams go side by side; missing sheets show as `AB`.
- Optional per-subject sheets with question-wise marks and the reason for every mark.
- Optional attendance sheet with day-by-day status and percentage.

### Sync between devices (Wi-Fi + Bluetooth)
- Every device shows a 6-digit **sync code**. Enter the same code on your
  phone, tablet and computers. That is the only setup.
- **Wi-Fi:** devices on the same network find each other automatically
  (mDNS/Bonjour) and sync. Photos of papers are copied too, so you can
  photograph sheets on your phone and check them on your laptop.
  You can also connect by address (shown on the Devices screen).
- **Bluetooth LE:** works with no Wi-Fi network. Devices of the same group
  find each other and exchange changes to classes, attendance, exams and marks.
  Photos are too large for Bluetooth and wait for the next Wi-Fi sync.
- Sync runs when a device appears, a few seconds after you change something,
  and every 3 minutes. If two devices edit the same record, the newer edit wins.

| Platform | Wi-Fi sync | Bluetooth sync | Camera capture |
|---|---|---|---|
| Android | ✅ | ✅ (visible + scans) | ✅ |
| iOS / iPadOS | ✅ | ✅ (visible + scans) | ✅ |
| macOS | ✅ | ✅ (visible + scans) | import files |
| Windows 10/11 | ✅ | ✅ (visible + scans) | import files |
| Linux | ✅ (needs Avahi) | scans only (BlueZ) – connects to phones/PCs that are visible | import files |

## Setup

### 1. Get the app
Each pull request and each merge to `main` builds every platform in GitHub Actions (`.github/workflows/build.yml`).
Download the build for your device from the run's **Artifacts**:
`teachers-aid-android` (APK), `teachers-aid-windows`, `teachers-aid-macos`,
`teachers-aid-linux`. iOS needs signing with your Apple developer account (see below).

Or build it yourself with [Flutter](https://docs.flutter.dev/get-started/install) 3.50+:

```bash
flutter pub get
flutter run                     # on a connected phone or this computer
flutter build apk --release     # Android
flutter build windows --release # Windows (run on Windows)
flutter build macos --release   # macOS (run on a Mac)
flutter build ios --release     # iOS (on a Mac, open ios/Runner.xcworkspace to sign)
flutter build linux --release   # Linux: needs libgtk-3-dev, ninja-build, clang, cmake
```

### 2. Choose an AI engine (for AI checking and paper setting)
In **Settings → AI engine** pick **Claude**, **ChatGPT** (OpenAI) or **Local**.
The checking and paper screens also show an engine chip to switch at any time.

**Claude:** create a key at <https://console.anthropic.com> → API keys and
paste it in **Settings → AI engine** on the device(s) that will check papers. The key
stays on that device; it is never sent to your other devices.
Attendance, class lists, Excel export and sync work without a key.

Model choice (Settings): Claude Opus 5.5 is the default and the most accurate
for handwriting and long answers; Sonnet 5.5 and Haiku 5.5 cost less for
large stacks of objective papers. Requests use structured JSON output, and the
marking scheme is cached so a stack of hundreds of sheets only pays full price
for it once.

**ChatGPT (OpenAI):** create a key at <https://platform.openai.com> → API keys
and add credit under Billing. A ChatGPT Plus / Pro subscription does **not**
include API use; the API is billed separately per use. Paste the key under
**ChatGPT** in Settings and press **Test key & list models** to check it and
see every model your account can use. GPT-6.2 Sol is the default; GPT-6.3
Astra is the most capable, GPT-6 Luna the cheapest. The app uses OpenAI's
Responses API with strict structured output, reads photos and PDFs, and asks
OpenAI not to store the requests (`store: false`). "Checking thoroughness" sets
the model's reasoning effort, the same as for Claude.

### 2b. Or use a local AI model (offline, no API key)
In **Settings → AI engine** choose **Local**.

On Windows (also macOS / Linux):
1. Install [Ollama](https://ollama.com).
2. In PowerShell, download a vision model that can read handwriting:
   `ollama pull qwen2.5vl:7b` (8 GB+ RAM or a GPU) or `ollama pull gemma3:4b` (smaller PCs).
3. In the app press **Test & list models** and pick the model.

LM Studio, llama.cpp server, Jan, vLLM and other **OpenAI-compatible** servers
work too: choose "OpenAI-compatible" and enter the server address
(LM Studio: `http://localhost:1234`). A phone or laptop can use the model on
another PC by entering that PC's address (e.g. `http://192.168.1.20:11434`;
start Ollama with `OLLAMA_HOST=0.0.0.0` so it accepts network connections).

Local models are free and work offline, but they are slower and usually less
accurate on handwriting than the online models, so review marks carefully. They read
images only: add photos of the pages, not PDF files. One sheet at a time is
the default; raise it only on a PC with a strong GPU.

### 3. Link your devices
Open **Devices** on each device and make the sync code the same. Keep Wi-Fi
and/or Bluetooth on. Devices appear in the list within a few seconds.

## Tips for accurate checking
- Photograph each page flat, in good light, filling the frame.
- Ask students to write their name and roll number on the first page.
- Review the marking scheme before "Check all": it is what every sheet is marked against.
- Use "Instructions for checking" for rules like "ignore spelling" or "½ mark off for missing units".
- Always look at sheets flagged **Needs review**. The AI is an assistant; the teacher has the final say on every mark.

## Contributing
Changes go through pull requests into `main`. `main` is protected: a pull
request needs an approving review from the code owner (see
`.github/CODEOWNERS`) before it can be merged, and force-pushes and deletion
are blocked.

## Privacy and security
- All data is stored on your devices (Settings shows the folder). There is no
  app server; nothing is uploaded except the pages sent to the chosen online AI (Claude or OpenAI) for checking
  (with a local model, nothing leaves your network).
- Sync requests are authenticated with an HMAC of the sync code, so devices
  without the code cannot read or change your data. Wi-Fi traffic itself is not
  encrypted, so use a trusted network (school or home Wi-Fi, or a phone hotspot).
  A 6-digit code is a convenience, not strong security: change it if it leaks.

## Project layout
```
lib/
  models/models.dart            data model + merge logic
  services/store.dart           local storage and settings
  services/ai_client.dart       common AI engine interface
  services/claude_client.dart   Claude Messages API (images, PDFs, retries)
  services/openai_client.dart   OpenAI Responses API (ChatGPT models)
  services/local_model_client.dart  Ollama / OpenAI-compatible local models
  services/ai_engine.dart       picks the engine chosen in Settings
  services/grading_service.dart marking scheme, grading, batch grader
  services/paper_generator.dart AI paper setting
  services/excel_export.dart    .xlsx reports
  services/pdf_export.dart      marked copies, printable papers
  services/sync/                Wi-Fi (HTTP + mDNS) and Bluetooth LE sync
  ui/                           screens
test/core_test.dart             merge, grading, local models, Excel, PDF and Wi-Fi sync tests
```

## Platform notes
- **Linux:** automatic Wi-Fi discovery needs the Avahi daemon (installed on most
  desktops); otherwise connect by address. Bluetooth needs BlueZ.
- **iOS:** the first launch asks for Local Network and Bluetooth permission;
  allow both for sync to work.
- **macOS:** the app is sandboxed with network, Bluetooth, camera and
  user-selected-file entitlements.
- **Fonts in PDFs:** Noto Sans (Latin) and Noto Sans Devanagari are bundled
  (SIL Open Font License, `assets/fonts/OFL.txt`).
