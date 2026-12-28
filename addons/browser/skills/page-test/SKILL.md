---
name: page-test
description: >
  Test a local web page in real browsers (Chromium and WebKit, Safari's engine) with the `page-test`
  command: layout on a phone-sized screen, light and dark mode, clicks and forms, syncing between two
  devices, screenshots. Use after changing a page, or when the user reports that one looks or behaves wrong.
---

# Test web pages (page-test)

**The project's own rules come first.** If they say to ask before using a browser (yoda.cc does), ask
the user and wait for the answer.

```
page-test [-t SECONDS] SCRIPT.py [FOLDER]
```

It runs a Playwright script (Python, sync or async) in a container that has no network and can only
read FOLDER (default: the current folder). The script gets:

- `PAGE_URL`: FOLDER, served on 127.0.0.1.
- `OUT`: the one folder it can write to. page-test prints its path; look at the screenshots there.

The first run downloads the browsers (about 1 GB, 4 GB on disk). Say so before you start it.

## Example

Both engines, iPhone-sized, light and dark:

```python
from playwright.sync_api import expect, sync_playwright

with sync_playwright() as p:
    for engine in (p.chromium, p.webkit):
        browser = engine.launch()
        for scheme in ("light", "dark"):
            context = browser.new_context(
                viewport={"width": 390, "height": 844}, device_scale_factor=3,
                is_mobile=True, has_touch=True, color_scheme=scheme)
            page = context.new_page()
            errors = []
            page.on("pageerror", lambda e: errors.append(str(e)))
            page.goto(f"{PAGE_URL}/index.html")
            expect(page.locator("h1")).to_be_visible()
            wide = page.evaluate("document.documentElement.scrollWidth > innerWidth")
            assert not wide, f"{engine.name} {scheme}: scrolls sideways"
            page.screenshot(path=f"{OUT}/{engine.name}-{scheme}.png", full_page=True)
            assert not errors, errors
            context.close()
        browser.close()
```

## Two phones that sync

Each context is its own device, with its own cookies and storage. Keep both open:

```python
phone_a, phone_b = browser.new_context(), browser.new_context()
a, b = phone_a.new_page(), phone_b.new_page()
a.goto(PAGE_URL); b.goto(PAGE_URL)
a.get_by_role("button", name="Add").click()
expect(b.locator("li")).to_have_count(1)
```

If the page needs a server, start a fake one in the script (`http.server` in a thread, on 127.0.0.1)
or answer its requests with `page.route(...)`. The real one can't be reached.

## Good to know

- Assert what must be true; a screenshot alone proves nothing. Then look at the screenshots too.
- WebKit here is not Safari on a real iPhone: no Safari toolbar or notch, no on-screen keyboard, other
  fonts, no home-screen install. Say so when it matters, and ask the user to check on the phone.
- Pages that load fonts, scripts or images from the internet look different here: there is no network.
- Never install anything in the container or change its flags. Only Playwright and Python's standard
  library are there.
- Leave test scripts in the project only if it wants them; otherwise write them to a temporary folder.
