# Camera screen: UX decisions

**Sourced findings and what they became**

| Finding | Decision here |
|---|---|
| Snapchat [opens straight to the camera](https://www.sec.gov/Archives/edgar/data/1564408/000156459019002053/snap-10k_20181231.htm) to make starting a photo easy | After the first run the app starts live. No home screen, no sign-in |
| Snapchat flips cameras with [an icon or a double-tap](https://help.snapchat.com/hc/en-us/articles/7012326414612-How-do-I-create-a-Snap) | Both work here |
| Apple's Camera: [pinch or preset zoom levels](https://support.apple.com/guide/iphone/camera-basics-iph263472f78/ios); [tap to focus, a brightness slider, a timer in the camera controls, grid and level](https://support.apple.com/guide/iphone/use-camera-tools-iph3dc593597/ios) | Same gestures and same jobs, so nothing has to be relearned ([Jakob's law](https://lawsofux.com/jakobs-law/)) |
| Apple HIG: explain before the system alert, [one button, titled like "Continue", never "Allow"](https://developer.apple.com/design/human-interface-guidelines/privacy) | First run has one filled "Continue" button. We depart from "no other actions" with a quiet "Import a photo instead", because the app is useful without a camera |
| NN/g: [ask for permission when the feature is used](https://www.nngroup.com/articles/permission-requests/) | Motion access is asked only when Level is switched on |
| Apple HIG: [44 pt hit areas](https://developer.apple.com/design/human-interface-guidelines/buttons); [Fitts's law](https://lawsofux.com/fittss-law/) | Every target is at least 44 px. The 78 px shutter, Find a shot, thumbnail and flip sit in the thumb zone; set-once options sit at the top |
| [Hick's law](https://lawsofux.com/hicks-law/), [Tesler's law](https://lawsofux.com/teslers-law/) | One row above the shutter changes with the task (idle, scanning, lining up, posing). The app works out zoom and brightness and offers them as one-tap buttons |
| [Von Restorff effect](https://lawsofux.com/von-restorff-effect/) | Only one warm-coloured control while idle: Find a shot |
| NN/g: [0.1 s feels instant](https://www.nngroup.com/articles/response-times-3-important-limits/); [Doherty threshold, 400 ms](https://lawsofux.com/doherty-threshold/) | The shutter reacts on touch; the picture is taken and the screen blinks on release, before any encoding. The shot finder loads in the background so the first scan is short |
| NN/g: [show percent done on long waits](https://www.nngroup.com/articles/progress-indicators/) | Real download percentage, then "Hold still, looking for a shot". No invented progress. Cancel is always there |
| NN/g: [keep most motion within 100 to 400 ms, shorter when seen often](https://www.nngroup.com/articles/animation-duration/); HIG: [motion is never the only channel](https://developer.apple.com/design/human-interface-guidelines/motion) | Blink 130 ms, photo to thumbnail 280 ms, frame reveal 260 ms. Reduced-motion turns them into plain changes |
| [Goal-gradient effect](https://lawsofux.com/goal-gradient-effect/) | The frame visibly grows to fill the view as you get closer to the shot |
| [Peak-end rule](https://lawsofux.com/peak-end-rule/) | The peak is lining up: corners close into a full frame and the shutter lights. The end is a clean, full-screen photo with Edit, Save or share, Retake |
| NN/g: [gestures are hard to discover and need a visible twin](https://www.nngroup.com/articles/contextual-menus/) | Double-tap has the flip button, pinch has the zoom pills, drawing has the frame button, swiping between shots has the arrow. One hint shows until first use |
| [Aesthetic-usability effect](https://lawsofux.com/aesthetic-usability-effect/), [Miller's law](https://lawsofux.com/millers-law/) | Photo first, quiet chrome; at most 3 shots, 4 shapes and 3 timer choices |

**Our own judgement (not sourced)**

- *Look:* the bright frame lines of rangefinder cameras. Dark bottle green keeps attention on the photo; pale yellow means "act here" or "lined up".
- *Gestures:* tap focuses, double-tap flips, one finger draws, moves or resizes the frame, two fingers always zoom. While a pose is being adjusted, both act on the pose until Done.
- *Steady light:* it comes on after 120 ms lined up and goes off after 350 ms clearly off, so it can't flicker.
- *Not colour alone:* lined up also shows a tick, the words "Lined up" and a closed frame, and is announced to screen readers.
- *No lost photos:* each shot is stored on the phone at once and stays until it is saved, shared, edited or deleted. Delete has Undo.
- *Honest limits:* no focus ring unless the phone really focuses, no torch button without a torch. iPhone Safari gives web pages no vibration, so feedback is visual.
- *Left out on purpose:* streaks, badges, reminders, ratings prompts, fake countdowns.
