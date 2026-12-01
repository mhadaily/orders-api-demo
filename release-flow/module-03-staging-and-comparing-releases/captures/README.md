# Module 3 captures (pending)

Only needed if no slot-capable plan and endpoints are available when recording.
If you can run the live beats, run them instead; real terminal output beats a capture.

Six labelled captures are listed in `captures.manifest.json` (beat, what must be
visible, what is not acceptable). **None exists.** Do not generate, mock or redraw
them. After a genuine capture: save the PNG here, fill its `capture` block
(date, who, kind, source, sha256, width, height), set `status` to `captured`, then:

```bash
python3 scripts/check_captures.py                     # consistency
python3 scripts/check_captures.py --require-complete  # exit 3 while any is pending
```

Mask subscription and tenant IDs. Label each image with its capture date.
