import Foundation

// a tab left with something typed into it keeps its page, since reloading it would empty the form
extension AppEnvironment {

    var rendererPolicyUnsavedInputTabIDs: Set<TabID> {
        tabsHoldingUnsavedInput.union(unsavedInputCheckGeneration.keys)
    }

    // held until the page answers, so the release the same tab switch can trigger never beats the check
    func checkForUnsavedInput(in tabID: TabID) {
        guard let contents = webContents[tabID], !contents.isClosed else { return }
        lastUnsavedInputCheck &+= 1
        let generation = lastUnsavedInputCheck
        unsavedInputCheckGeneration[tabID] = generation
        Task { @MainActor [weak self, weak contents] in
            var holds = false
            if let contents { holds = await Self.pageHoldsUnsavedInput(contents) }
            guard let self, unsavedInputCheckGeneration[tabID] == generation else { return }
            unsavedInputCheckGeneration.removeValue(forKey: tabID)
            if holds { tabsHoldingUnsavedInput.insert(tabID) } else { tabsHoldingUnsavedInput.remove(tabID) }
        }
    }

    // read in the isolated world, so a page that replaces the input getters can neither see it nor answer for it
    static func pageHoldsUnsavedInput(_ contents: any WebContents) async -> Bool {
        let raw: Any?
        if let webKit = contents as? WebKitWebContents {
            raw = try? await webKit.evaluateJavaScript(unsavedInputProbe, inIsolatedWorld: true)
        } else {
            raw = try? await contents.evaluateJavaScript(unsavedInputProbe)
        }
        if let value = raw as? Bool { return value }
        return (raw as? NSNumber)?.boolValue ?? false
    }

    static let unsavedInputProbe = """
    (function () {
      var SKIP = { hidden: 1, submit: 1, button: 1, reset: 1, image: 1, range: 1, color: 1 };
      function selectChanged(select) {
        var options = select.options, first = -1;
        for (var i = 0; i < options.length; i++) {
          if (select.multiple) { if (options[i].selected !== options[i].defaultSelected) return true; }
          else if (options[i].defaultSelected) { first = i; }
        }
        return select.multiple ? false : select.selectedIndex !== (first < 0 ? 0 : first);
      }
      function holds(root) {
        var all = root.querySelectorAll('*');
        for (var i = 0; i < all.length; i++) {
          var e = all[i], tag = e.tagName;
          if (tag === 'INPUT') {
            var type = (e.type || '').toLowerCase();
            if (SKIP[type]) continue;
            if (type === 'file') { if (e.files && e.files.length) return true; continue; }
            if (type === 'checkbox' || type === 'radio') { if (e.checked !== e.defaultChecked) return true; continue; }
            if (e.value !== e.defaultValue) return true;
          } else if (tag === 'TEXTAREA') {
            if (e.value !== e.defaultValue) return true;
          } else if (tag === 'SELECT') {
            if (selectChanged(e)) return true;
          } else if (e.isContentEditable && e.parentElement && !e.parentElement.isContentEditable && (e.textContent || '').trim() !== '') {
            return true;
          }
          if (e.shadowRoot && holds(e.shadowRoot)) return true;
        }
        return false;
      }
      try { return holds(document); } catch (error) { return false; }
    })()
    """
}
