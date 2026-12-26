# stillroom

a local jpeg and fujifilm raf review app for macos 14 or later.

## review a folder

open a folder with ⌘o or drop it on the window. subfolders are included. a jpeg and raf with the same base name in the same folder appear together, with the camera jpeg shown first. standalone raf files use the preview available through imageio.

| key | action |
| --- | --- |
| d / f | mark no / yes and advance |
| ← / → | move without voting |
| 1–9 | name an unused shortcut or toggle someone on this photo |
| ⌘z or delete | undo the last vote or tag |
| space | switch between the grid and a single photo |
| esc | leave zoom, go back from done, or reset filters |
| ⌘e | export the yes picks for the current person or everyone |

double-click the main preview to zoom. choose people to rename someone or filter the shoot. renaming a person updates that number across all folders. use done to inspect your keepers before copying all originals, jpeg only, or raw only into a new folder. no never deletes a file.

## storage

the local catalog at ~/Library/Application Support/stillroom/catalog.json remembers recent folders, last positions, votes, and names. photos are referenced by directory and filename stem. moving or renaming them can disconnect the old marks, and replacing a shot at the same path can reuse them. exported files are unedited copies. the hidden .stillroom-export marker prevents nested exports from appearing on the next scan of a parent folder.

## development

run **swift test** and **./build.sh** with xcode installed. the script creates an ad hoc signed mac app in dist/stillroom.app. the app has no network services or external package dependencies.
