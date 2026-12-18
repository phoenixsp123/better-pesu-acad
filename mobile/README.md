# Better PESU Acad — iOS & Android Mobile App

Native cross-platform Flutter app for iPhone (iOS) and Android with full feature parity:
- **Study Space & PDF Viewer:** Browse synced slides, Search, Saved/Recent tabs, high-DPI pinch-to-zoom PDF viewer (`PDFKit` on iOS, `PdfRenderer` on Android), page jump, Focus Mode, Share/Save copy, and Pomodoro timer.
- **Ask AI About Slides:** Multi-provider AI assistant (Google Gemini, Anthropic Claude, OpenAI GPT, Groq, OpenRouter, DeepSeek, Mistral, Ollama, or any OpenAI-compatible API) that indexes and searches across all available lecture PDFs with clickable page citations.
- **Attendance Hub:** Sync from PESU Academy, quick `+1 Attend` / `+1 Miss`, edit all values (counts, code, name, semester, target %), interactive What-If Bunk Simulator, and CSV import/export.
- **Timetable & Assignments:** Weekly Mon–Sat schedule and assignment tracker with full add/edit/delete support.
- **GPA & ISA Predictor:** Fetch ISA marks from PESU, adjust all sliders/inputs/max marks, toggle CIE mode, and predict live SGPA.
- **Study Analytics & Themes:** Focus stats, 7-day trend chart, and all 5 themes.
- **Optional Mac Wi-Fi Sync:** Pull already-converted slides and data from your Mac running `python app.py --server-only --lan`.

## Running on Your iPhone
1. Connect your iPhone to your Mac via USB (and enable Developer Mode in **Settings → Privacy & Security → Developer Mode** on iOS).
2. Open Xcode signing once:
   ```bash
   open ios/Runner.xcworkspace
   ```
   Select **Runner → Signing & Capabilities**, choose your Apple ID **Team**, and set a unique Bundle Identifier if needed.
3. Run directly onto your iPhone:
   ```bash
   flutter run
   ```
   Or launch on the iOS Simulator:
   ```bash
   open -a Simulator
   flutter run -d "iPhone 17 Pro"
   ```

## Building for Android
Once Android SDK / Android Studio is installed:
```bash
flutter build apk --release
```
The APK will be generated at `build/app/outputs/flutter-apk/app-release.apk`.
