import Foundation

/// JavaScript run inside pages. Every script is self-contained (no globals left behind) except the
/// `data-bimo-ref` numbers it puts on interactive elements so later clicks can find them.
enum BrowserScripts {
    /// Helpers shared by the scripts below.
    static let prelude = #"""
    const bimoClean = s => (s || '').replace(/\s+/g, ' ').trim();
    const bimoVisible = el => {
      if (!el.isConnected) return false;
      const r = el.getBoundingClientRect();
      if (r.width <= 0 || r.height <= 0) return false;
      const st = getComputedStyle(el);
      return st.visibility !== 'hidden' && st.display !== 'none';
    };
    const bimoLabel = el => {
      let t = el.getAttribute('aria-label') || '';
      if (!t && el.getAttribute('aria-labelledby')) {
        t = el.getAttribute('aria-labelledby').split(' ').map(id => { const x = document.getElementById(id); return x ? x.innerText : ''; }).join(' ');
      }
      if (!t && el.labels && el.labels.length) t = el.labels[0].innerText;
      if (!t && !['INPUT', 'SELECT', 'TEXTAREA'].includes(el.tagName)) t = el.innerText || '';
      if (!t) t = el.getAttribute('placeholder') || el.getAttribute('title') || el.getAttribute('alt') || '';
      if (!t && el.tagName === 'INPUT' && ['submit', 'button', 'reset'].includes((el.type || '').toLowerCase())) t = el.value;
      if (!t) { const img = el.querySelector && el.querySelector('img[alt]'); if (img) t = img.alt; }
      if (!t) t = el.getAttribute('name') || '';
      return bimoClean(t).slice(0, 100);
    };
    const bimoByRef = ref => document.querySelector('[data-bimo-ref="' + ref + '"]');
    const bimoInfo = el => {
      if (!el) return null;
      const tag = el.tagName.toLowerCase();
      const type = (el.getAttribute('type') || '').toLowerCase();
      const form = el.form || (el.closest ? el.closest('form') : null);
      const formIsSearch = !!el.closest('[role=search]') || (!!form && (form.getAttribute('role') === 'search'
        || /search|query/i.test(form.getAttribute('action') || '') || !!form.querySelector('input[type=search]')));
      const editable = el.isContentEditable || tag === 'textarea'
        || (tag === 'input' && !['checkbox', 'radio', 'submit', 'button', 'image', 'file', 'reset', 'range', 'color', 'hidden'].includes(type));
      return {
        tag, type, role: (el.getAttribute('role') || '').toLowerCase(), label: bimoLabel(el),
        href: tag === 'a' ? el.href : null, inForm: !!form, formIsSearch,
        formHasPassword: !!form && !!form.querySelector('input[type=password]'),
        isSubmit: (tag === 'button' && (type === '' || type === 'submit') && !!form) || (tag === 'input' && (type === 'submit' || type === 'image')),
        isPassword: type === 'password', autocomplete: (el.getAttribute('autocomplete') || '').toLowerCase(),
        name: el.getAttribute('name') || el.id || '', editable
      };
    };
    """#

    static let interactiveSelector = "a[href], button, input:not([type=hidden]), select, textarea, [role=button], [role=link], [role=tab], [role=menuitem], [role=checkbox], [role=radio], [role=searchbox], [role=combobox], [role=option], [contenteditable=''], [contenteditable=true], summary"

    /// Numbers the visible interactive elements and returns readable text plus a list of them.
    static func snapshot(textOffset: Int, maxText: Int, elementOffset: Int, maxElements: Int, find: String?) -> String {
        let options: JSONValue = ["offset": .number(Double(textOffset)), "maxText": .number(Double(maxText)),
                                  "elOffset": .number(Double(elementOffset)), "maxEls": .number(Double(maxElements)),
                                  "find": find.map { .string($0) } ?? .null,
                                  "sel": .string(interactiveSelector)]
        return "((opts) => {\n" + prelude + #"""
          document.querySelectorAll('[data-bimo-ref]').forEach(e => e.removeAttribute('data-bimo-ref'));
          const items = [];
          let n = 0;
          for (const el of document.querySelectorAll(opts.sel)) {
            if (!bimoVisible(el) || el.closest('[aria-hidden=true]')) continue;
            n += 1;
            el.setAttribute('data-bimo-ref', String(n));
            if (n <= opts.elOffset || items.length >= opts.maxEls) continue;
            const i = bimoInfo(el);
            let line = '[' + n + '] ';
            if (i.tag === 'a') {
              line += 'link "' + i.label + '"' + (i.href ? ' -> ' + i.href.slice(0, 160) : '');
            } else if (i.tag === 'select') {
              const names = Array.from(el.options).map(o => bimoClean(o.text));
              const chosen = el.selectedIndex >= 0 ? bimoClean(el.options[el.selectedIndex].text) : '';
              line += 'dropdown "' + i.label + '" selected: "' + chosen + '" options: ' + names.slice(0, 15).join(' | ') + (names.length > 15 ? ' ...' : '');
            } else if (i.tag === 'input' && (i.type === 'checkbox' || i.type === 'radio')) {
              line += i.type + ' "' + i.label + '"' + (el.checked ? ' (checked)' : ' (not checked)');
            } else if (i.editable) {
              line += 'text field' + (i.type && i.type !== 'text' ? '[' + i.type + ']' : '') + ' "' + i.label + '"';
              if (i.isPassword) line += ' (password: Bimo never types here)';
              else if (el.value) line += ' value: "' + bimoClean(el.value).slice(0, 80) + '"';
            } else {
              line += (i.role || i.tag) + ' "' + i.label + '"';
            }
            if (i.isSubmit) line += ' (submits a form)';
            items.push(line);
          }
          const raw = (document.body ? document.body.innerText : '') || '';
          const text = raw.split('\n').map(l => l.replace(/[ \t ]+/g, ' ').trim()).filter(l => l).join('\n');
          let snippets = null;
          if (opts.find) {
            snippets = [];
            const q = opts.find.toLowerCase();
            const lower = text.toLowerCase();
            let idx = lower.indexOf(q);
            while (idx >= 0 && snippets.length < 8) {
              snippets.push(text.slice(Math.max(0, idx - 250), idx + q.length + 250));
              idx = lower.indexOf(q, idx + q.length + 250);
            }
          }
          return { url: location.href, title: document.title, textLength: text.length,
                   text: text.slice(opts.offset, opts.offset + opts.maxText), elementCount: n, elements: items, snippets };
        })(\#(options.jsonString))
        """#
    }

    static func elementInfo(ref: Int) -> String {
        "(() => {\n" + prelude + "\nreturn bimoInfo(bimoByRef(\(ref)));\n})()"
    }

    static let activeElementInfo = "(() => {\n" + prelude + """

      const el = document.activeElement;
      if (!el || el === document.body || el === document.documentElement) return null;
      return bimoInfo(el);
    })()
    """

    /// Scrolls the element into view and says where to click, and whether something covers it.
    static func prepareClick(ref: Int) -> String {
        "(() => {\n" + prelude + """

          const el = bimoByRef(\(ref));
          if (!el) return { error: 'gone' };
          const a = el.closest('a[target]');
          if (a) a.removeAttribute('target');
          el.scrollIntoView({ block: 'center', inline: 'center' });
          const r = el.getBoundingClientRect();
          const x = r.left + r.width / 2, y = r.top + r.height / 2;
          const hit = document.elementFromPoint(x, y);
          const ok = !!hit && (hit === el || el.contains(hit) || hit.contains(el)
            || (el.labels && Array.from(el.labels).some(l => l.contains(hit))));
          return { x, y, ok, inView: !!hit, cover: ok || !hit ? null : (bimoLabel(hit) || hit.tagName.toLowerCase()) };
        })()
        """
    }

    static func jsClick(ref: Int) -> String {
        "(() => { const el = document.querySelector('[data-bimo-ref=\"\(ref)\"]'); if (!el) return false; el.click(); return true; })()"
    }

    static func focus(ref: Int, clear: Bool) -> String {
        """
        (() => {
          const el = document.querySelector('[data-bimo-ref="\(ref)"]');
          if (!el) return { error: 'gone' };
          el.scrollIntoView({ block: 'center' });
          el.focus();
          if (\(clear ? "true" : "false")) {
            if (typeof el.value === 'string' && el.select) { el.select(); }
            else if (el.isContentEditable) {
              const range = document.createRange(); range.selectNodeContents(el);
              const s = getSelection(); s.removeAllRanges(); s.addRange(range);
            }
          } else if (el.setSelectionRange && typeof el.value === 'string') {
            try { el.setSelectionRange(el.value.length, el.value.length); } catch (e) {}
          }
          return { ok: document.activeElement === el || el.contains(document.activeElement) };
        })()
        """
    }

    static func value(ref: Int) -> String {
        "(() => { const el = document.querySelector('[data-bimo-ref=\"\(ref)\"]'); if (!el) return null; return el.isContentEditable ? el.innerText : el.value; })()"
    }

    static func selectOption(ref: Int, option: String) -> String {
        """
        ((wanted) => {
          const el = document.querySelector('[data-bimo-ref="\(ref)"]');
          if (!el || el.tagName !== 'SELECT') return { error: 'This element is not a dropdown.' };
          const w = wanted.toLowerCase().trim();
          const all = Array.from(el.options);
          const opt = all.find(o => o.text.trim().toLowerCase() === w || o.value.toLowerCase() === w)
            || all.find(o => o.text.toLowerCase().includes(w));
          if (!opt) return { error: 'No option matches.', options: all.map(o => o.text.trim()).slice(0, 40) };
          el.value = opt.value;
          el.dispatchEvent(new Event('input', { bubbles: true }));
          el.dispatchEvent(new Event('change', { bubbles: true }));
          return { selected: el.options[el.selectedIndex].text.trim() };
        })(\(JSONValue.string(option).jsonString))
        """
    }

    static let duckDuckGoResults = #"""
    (() => Array.from(document.querySelectorAll('.result')).filter(r => !r.classList.contains('result--ad')).map(r => {
      const a = r.querySelector('a.result__a');
      const sn = r.querySelector('.result__snippet');
      return a ? { title: a.innerText.trim(), href: a.getAttribute('href'), snippet: sn ? sn.innerText.trim() : '' } : null;
    }).filter(x => x).slice(0, 15))()
    """#

    static let bingResults = #"""
    (() => Array.from(document.querySelectorAll('li.b_algo')).map(li => {
      const a = li.querySelector('h2 a');
      const p = li.querySelector('.b_caption p, p');
      return a ? { title: a.innerText.trim(), href: a.href, snippet: p ? p.innerText.trim() : '' } : null;
    }).filter(x => x).slice(0, 15))()
    """#
}
