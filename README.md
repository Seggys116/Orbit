<h1 align="center">
  <img src="https://raw.githubusercontent.com/Seggys116/Orbit/main/.github/assets/hero.svg" alt="Orbit. The open-source Arc we have all been waiting for." width="900" />
</h1>

<p align="center">
  A native browser for Mac, iPhone and iPad, built on WebKit.<br />
  Local-first. No account, no telemetry.
</p>

<p align="center">
  <a href="https://github.com/Seggys116/Orbit/releases/latest"><img src="https://img.shields.io/github/v/release/Seggys116/Orbit?style=flat-square&label=release&color=7a5cf0&labelColor=1a1140" alt="Latest release" /></a>
  <img src="https://img.shields.io/badge/macOS-15.4%2B-8f5fd0?style=flat-square&labelColor=1a1140" alt="macOS 15.4 or later" />
  <img src="https://img.shields.io/badge/iOS%20%C2%B7%20iPadOS-26%2B-c8647f?style=flat-square&labelColor=1a1140" alt="iOS and iPadOS 26 or later" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-AGPL--3.0-e9a56b?style=flat-square&labelColor=1a1140" alt="AGPL-3.0 licence" /></a>
</p>

<p align="center">
  <a href="https://github.com/Seggys116/Orbit/releases/latest"><b>Download for Mac</b></a>
  &nbsp;&nbsp;·&nbsp;&nbsp;
  <a href="#on-the-mac">On the Mac</a>
  &nbsp;&nbsp;·&nbsp;&nbsp;
  <a href="#on-iphone-and-ipad">On iPhone and iPad</a>
  &nbsp;&nbsp;·&nbsp;&nbsp;
  <a href="#building">Building</a>
</p>

<p align="center">
  <img src="https://raw.githubusercontent.com/Seggys116/Orbit/main/.github/assets/window.png" alt="An Orbit window: the sidebar in a blue-themed Work space with a favourites grid, a Q4 Launches folder and today's tabs, next to a loaded page." width="900" />
</p>

<p align="center">
  <img src="https://raw.githubusercontent.com/Seggys116/Orbit/main/.github/assets/divider.svg" alt="" width="900" />
</p>

## On the Mac

<table>
  <tr>
    <td width="50%" valign="top">
      <img src="https://raw.githubusercontent.com/Seggys116/Orbit/main/.github/assets/sidebar.png" alt="Orbit's sidebar in a violet-themed Personal space: a favourites grid, a Reading folder of pinned tabs, today's tabs, and the space switcher along the bottom." />
      <h3>Spaces and a sidebar</h3>
      <p>Each space has its own colour, favourites, pinned tabs and folders. Today's tabs sit underneath, and the switcher along the bottom moves between spaces.</p>
    </td>
    <td width="50%" valign="top">
      <img src="https://raw.githubusercontent.com/Seggys116/Orbit/main/.github/assets/command-bar.png" alt="Orbit's command bar open over a page, the query “design” typed in, ranking an open tab above favourites and Google suggestions." />
      <h3>Command bar</h3>
      <p>One field for everything. It ranks the tabs you already have open above favourites and search suggestions, so you switch instead of opening a duplicate.</p>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <img src="https://raw.githubusercontent.com/Seggys116/Orbit/main/.github/assets/split-view.png" alt="Three panes side by side in one Orbit window, each with its own address bar and its own page loaded." />
      <h3>Split view</h3>
      <p>Put pages side by side in one window. Each pane keeps its own address bar, and a split moves through the sidebar as a single row.</p>
    </td>
    <td width="50%" valign="top">
      <img src="https://raw.githubusercontent.com/Seggys116/Orbit/main/.github/assets/window-focus.png" alt="An Orbit window with the sidebar hidden, the page running the full width of the content card." />
      <h3>Out of the way</h3>
      <p>Hide the sidebar and the page takes the whole window. The chrome comes back when you reach for it.</p>
    </td>
  </tr>
</table>

<table>
  <tr>
    <td width="33%" valign="top">
      <b>Chrome extensions</b><br />
      Loaded through WebKit's extension controller, with Orbit's own wrapper for the <code>chrome</code> namespaces WebKit leaves out.
    </td>
    <td width="33%" valign="top">
      <b>iCloud sync</b><br />
      Spaces, tabs, pinned tabs and folders stay in step between your devices through your own iCloud. Orbit has no servers and no account.
    </td>
    <td width="33%" valign="top">
      <b>Temporary space</b><br />
      A space for tabs you do not mean to keep. It clears itself on quit, or after an hour, a day or a week.
    </td>
  </tr>
  <tr>
    <td width="33%" valign="top">
      <b>Developer tools</b><br />
      Built in, and free when closed: a page pays nothing for them until you open them on its tab.
    </td>
    <td width="33%" valign="top">
      <b>Easy on memory</b><br />
      Idle tabs are freed to make room, but never one with a half-filled form or an unsent draft.
    </td>
    <td width="33%" valign="top">
      <b>Picture in picture</b><br />
      Video keeps playing in its own window while you move on to another tab.
    </td>
  </tr>
</table>

<p align="center">
  <img src="https://raw.githubusercontent.com/Seggys116/Orbit/main/.github/assets/divider.svg" alt="" width="900" />
</p>

## On iPhone and iPad

The same spaces, tabs and folders, redrawn for touch with Liquid Glass chrome. It runs on iPhone, iPad and the iPhone Duo, on iOS and iPadOS 26 or later.

<p align="center">
  <img src="https://raw.githubusercontent.com/Seggys116/Orbit/main/.github/assets/ios.png" alt="Orbit on three devices: an iPad with the sidebar docked beside a Wikipedia page, an iPhone Duo on Orbit's GitHub page, and an iPhone on the Orbit website." width="900" />
</p>

<table>
  <tr>
    <td width="33%" valign="top">
      <b>A sidebar that docks</b><br />
      On iPad the sidebar sits beside the page instead of covering it. In landscape on iPhone it becomes a rail around the Dynamic Island.
    </td>
    <td width="33%" valign="top">
      <b>Swipes for everything</b><br />
      Swipe between tabs, swipe past the last one into a new tab page, swipe from the edges for back and forward, and swipe up for the overview.
    </td>
    <td width="33%" valign="top">
      <b>Split View</b><br />
      Two real windows side by side on iPad, each with its own tabs.
    </td>
  </tr>
  <tr>
    <td width="33%" valign="top">
      <b>Made for the Duo</b><br />
      Layouts that use the space beside the camera and round the page to the bezel.
    </td>
    <td width="33%" valign="top">
      <b>Command bar</b><br />
      It sits just above the keyboard, where your thumb already is, and closes the moment you are done.
    </td>
    <td width="33%" valign="top">
      <b>Continues from your Mac</b><br />
      With iCloud sync on, your spaces and tabs are already there when you pick up the phone.
    </td>
  </tr>
</table>

<p align="center">
  <img src="https://raw.githubusercontent.com/Seggys116/Orbit/main/.github/assets/divider.svg" alt="" width="900" />
</p>

## Building

<table>
  <tr>
    <th align="left">App</th>
    <th align="left">Scheme</th>
    <th align="left">Runs on</th>
  </tr>
  <tr>
    <td>Orbit for Mac</td>
    <td><code>Orbit</code></td>
    <td>macOS 15.4 or later</td>
  </tr>
  <tr>
    <td>Orbit for iPhone and iPad</td>
    <td><code>OrbitMobile</code></td>
    <td>iOS and iPadOS 26 or later</td>
  </tr>
</table>

```
git clone https://github.com/Seggys116/Orbit.git
cd Orbit
open Orbit.xcodeproj
```

Pick a scheme and press Build. There is no bootstrap step to run first.

The app renders with the system WebKit. Chrome extensions load through WebKit's
extension controller, with Orbit's chrome API wrapper for the namespaces WebKit
does not implement itself.

<p align="center">
  <img src="https://raw.githubusercontent.com/Seggys116/Orbit/main/.github/assets/divider.svg" alt="" width="900" />
</p>

<p align="center">
  Licensed under <a href="LICENSE">AGPL-3.0</a>.
</p>

<p align="center">
  <a href="https://www.buymeacoffee.com/seggy116"><img src="https://cdn.buymeacoffee.com/buttons/v2/default-violet.png" alt="Buy me a coffee" height="50" /></a>
</p>
