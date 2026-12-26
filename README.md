# essa

a local jpeg and fujifilm raf review app for macos 14 or later.

## review a folder

open a folder with ⌘o or drop it on the window. subfolders are included. a jpeg and raf with the same base name in the same folder appear together, with the camera jpeg shown first. standalone raf files use the preview available through imageio.

| key | action |
| --- | --- |
| ↑ / ↓ | previous / next photo without voting |
| ← or d | mark no and advance |
| → or f | mark yes and advance |
| 1–9 | name an unused shortcut or toggle someone on this photo |
| ⌘z or delete | undo the last vote or tag |
| space | switch between the grid and a single photo |
| esc | leave zoom, go back from done, or reset filters |
| ⌘e | export the yes picks for the current person or everyone |

double-click the main preview to zoom. choose people to rename someone or filter the shoot. renaming a person updates that number across all folders. use done to inspect your keepers before copying all originals, jpeg only, or raw only into a new folder. no never deletes a file.

## storage

the local catalog at ~/Library/Application Support/stillroom/catalog.json remembers recent folders, last positions, votes, and names. photos are referenced by directory and filename stem. moving or renaming them can disconnect the old marks, and replacing a shot at the same path can reuse them. exported files are unedited copies. the hidden .stillroom-export marker prevents nested exports from appearing on the next scan of a parent folder.

## development

run **swift test** and **./build.sh** with xcode installed. the script creates an ad hoc signed mac app in dist/essa.app. the app has no network services or external package dependencies.

## browse a usb camera

choose **browse camera** or press ⌘k. set the x100vi to usb card reader, connect the cable and switch the camera on. allow essa access to removable volumes when macos asks. if needed, check system settings → privacy & security → files and folders → essa. close other apps using the camera.

choose **open on connection** in the camera menu to have macos open essa for that usb camera. turn it off in the same menu. a new connection waits for any active copy or dialog to finish. closing the camera keeps it closed until you reconnect or press ⌘k.

review as soon as previews appear. the bottom bar shows how many photos have arrived and the percentage when the camera reports one. new batches append in arrival order. if you haven’t started reviewing, essa resumes your last photo when it arrives. imports unlock after the scan so matching jpeg and raf files can be copied together.

essa uses image capture to list photos and requests previews on demand. when the camera supplies a small thumbnail for a raw shot, essa also tries to read the embedded jpeg from the raf. preview size and speed depend on the camera. preview images are kept in memory. the local catalog remembers choices and tags separately from folder reviews.

mark your picks with f. choose done → import, select the formats, then choose a destination. the app copies only the matching picks into a fresh folder and leaves the camera files alone. imported photos keep their choices and people tags in the local catalog. wait for the copy to finish before disconnecting. use the camera menu to close the session.
