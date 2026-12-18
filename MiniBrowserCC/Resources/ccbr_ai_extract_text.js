(function () {
  try {
    // Helper function to clean and normalize text
    function cleanText(text) {
      return (text || "").replace(/\s+/g, " ").trim();
    }

    // Helper function to extract text from an element
    function extractTextFromElement(element) {
      if (!element) return "";
      var clone = element.cloneNode(true);
      clone
        .querySelectorAll(
          'script, style, noscript, nav, header, footer, aside, [role="navigation"], [role="banner"], [role="contentinfo"], [role="complementary"]'
        )
        .forEach(function (el) {
          el.remove();
        });
      return cleanText(clone.innerText || clone.textContent);
    }

    // Check if document is ready
    if (document.readyState === "loading") {
      return "ERROR_PAGE_NOT_READY";
    }

    var body = document.body;
    if (!body) {
      return "ERROR_NO_BODY";
    }

    var text = "";
    // Minimum length threshold to consider content valid (filters out navigation, headers, etc.)
    var minLength = 50;

    // Strategy 1: Try semantic HTML5 elements and ARIA roles
    var selectors = [
      "article",
      "main",
      '[role="main"]',
      '[role="article"]',
      ".content",
      "#content",
      ".main-content",
      "#main-content",
      ".post",
      ".article",
      '[class*="content"]',
      '[id*="content"]',
    ];

    var seenElements = new Set();
    var goodCandidates = [];

    selectors.forEach(function (selector) {
      Array.prototype.forEach.call(
        document.querySelectorAll(selector),
        function (el) {
          if (seenElements.has(el)) return;
          seenElements.add(el);
          var candidateText = extractTextFromElement(el);
          if (candidateText && candidateText.length >= minLength) {
            goodCandidates.push({
              text: candidateText,
              length: candidateText.length,
            });
          }
        }
      );
    });

    // Choose the best candidate (longest one)
    if (goodCandidates.length > 0) {
      text = goodCandidates.reduce(function (best, candidate) {
        return candidate.length > best.length ? candidate : best;
      }).text;
    }

    // Strategy 2: If no good content found, try body but exclude common non-content areas
    if (!text || text.length < minLength) {
      var clone = body.cloneNode(true);
      clone
        .querySelectorAll(
          'script, style, noscript, nav, header, footer, aside, [role="navigation"], [role="banner"], [role="contentinfo"], [role="complementary"], .nav, .navbar, .header, .footer, .sidebar, .menu, .advertisement, .ads, [class*="nav"], [class*="menu"], [class*="sidebar"], [class*="ad"]'
        )
        .forEach(function (el) {
          el.remove();
        });
      text = cleanText(clone.innerText || clone.textContent);
    }

    // Strategy 3: If still empty, try getting all paragraphs
    if (!text || text.length < minLength) {
      var paragraphs = Array.prototype.slice.call(
        body.querySelectorAll("p"),
        0,
        20
      );
      var paragraphTexts = paragraphs
        .map(function (p) {
          return cleanText(p.innerText || p.textContent);
        })
        .filter(function (pText) {
          return pText.length > 10;
        });
      if (paragraphTexts.length > 0) {
        text = paragraphTexts.join(" ");
      }
    }

    // Strategy 4: Last resort - get all text from body but filter out very short segments
    if (!text || text.length < minLength) {
      var lines = (body.innerText || body.textContent || "")
        .split(/\n/)
        .filter(function (line) {
          return line.trim().length > 20;
        });
      text = cleanText(lines.join(" "));
    }

    // Final validation
    if (!text || text.length === 0) {
      return "ERROR_EMPTY_TEXT";
    }

    if (text.length < 10) {
      return "ERROR_EMPTY_AFTER_TRIM";
    }

    // Limit to reasonable length (e.g., 50000 characters)
    if (text.length > 50000) {
      text = text.substring(0, 50000) + "...";
    }

    return text;
  } catch (e) {
    return "ERROR_EXCEPTION: " + e.message;
  }
})();
