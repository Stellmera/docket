/* 西窗 Docket 官网交互：复制、选项卡、滚动显现 */
(function () {
  'use strict';

  document.documentElement.classList.add('js');

  var nav = document.getElementById('siteNav');
  if (nav) {
    var onScroll = function () {
      nav.classList.toggle('scrolled', window.scrollY > 8);
    };
    window.addEventListener('scroll', onScroll, { passive: true });
    onScroll();
  }

  // 复制按钮
  var statusEl = document.getElementById('copyStatus');
  function announce(msg) {
    if (!statusEl) return;
    statusEl.textContent = '';
    window.setTimeout(function () { statusEl.textContent = msg; }, 30);
  }

  function fallbackCopy(text) {
    var ta = document.createElement('textarea');
    ta.value = text;
    ta.setAttribute('readonly', '');
    ta.style.position = 'fixed';
    ta.style.left = '-9999px';
    ta.style.top = '0';
    document.body.appendChild(ta);
    ta.select();
    var ok = false;
    try { ok = document.execCommand('copy'); } catch (e) { ok = false; }
    document.body.removeChild(ta);
    return ok;
  }

  function copyText(text) {
    if (navigator.clipboard && window.isSecureContext) {
      return navigator.clipboard.writeText(text).then(function () { return true; }, function () {
        return fallbackCopy(text);
      });
    }
    return Promise.resolve(fallbackCopy(text));
  }

  function resolveText(btn) {
    var targetId = btn.getAttribute('data-copy-target');
    if (targetId) {
      var target = document.getElementById(targetId);
      return target ? target.textContent.trim() : '';
    }
    var block = btn.closest('.code-block, .light-code, .prompt-code');
    if (!block) return '';
    var pre = block.querySelector('pre');
    return pre ? pre.textContent.trim() : '';
  }

  var buttons = document.querySelectorAll('[data-copy], [data-copy-target]');
  Array.prototype.forEach.call(buttons, function (btn) {
    if (!btn.hasAttribute('data-label')) {
      btn.setAttribute('data-label', btn.textContent.trim());
    }
    var timer = null;
    btn.addEventListener('click', function () {
      var text = resolveText(btn);
      if (!text) {
        announce('没有找到可复制的内容');
        return;
      }
      var label = btn.getAttribute('data-label') || '复制';
      copyText(text).then(function (ok) {
        if (timer) window.clearTimeout(timer);
        if (ok) {
          btn.textContent = '已复制 ✓';
          btn.classList.add('copied');
          btn.classList.remove('failed');
          announce(label === '复制' ? '已复制到剪贴板' : label + '已复制到剪贴板');
        } else {
          btn.textContent = '复制失败，请手动选择';
          btn.classList.add('failed');
          btn.classList.remove('copied');
          announce('复制失败，请手动选择文本复制');
        }
        timer = window.setTimeout(function () {
          btn.textContent = label;
          btn.classList.remove('copied', 'failed');
        }, 2000);
      });
    });
  });

  // Agent 接入选项卡
  var tabs = Array.prototype.slice.call(document.querySelectorAll('.code-tab'));
  function selectTab(tab, focus) {
    tabs.forEach(function (t) {
      var selected = t === tab;
      t.setAttribute('aria-selected', selected ? 'true' : 'false');
      t.tabIndex = selected ? 0 : -1;
      var panel = document.getElementById(t.getAttribute('aria-controls'));
      if (panel) {
        panel.classList.toggle('active', selected);
        if (selected) panel.removeAttribute('hidden');
        else panel.setAttribute('hidden', '');
      }
    });
    if (focus) tab.focus();
  }
  tabs.forEach(function (tab, index) {
    tab.addEventListener('click', function () { selectTab(tab, false); });
    tab.addEventListener('keydown', function (e) {
      var next = null;
      if (e.key === 'ArrowRight' || e.key === 'ArrowDown') next = tabs[(index + 1) % tabs.length];
      if (e.key === 'ArrowLeft' || e.key === 'ArrowUp') next = tabs[(index - 1 + tabs.length) % tabs.length];
      if (e.key === 'Home') next = tabs[0];
      if (e.key === 'End') next = tabs[tabs.length - 1];
      if (next) {
        e.preventDefault();
        selectTab(next, true);
      }
    });
  });

  // 滚动显现
  var reveals = document.querySelectorAll('.reveal');
  var reduce = window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches;
  if (reduce || !('IntersectionObserver' in window)) {
    Array.prototype.forEach.call(reveals, function (el) { el.classList.add('is-in'); });
  } else {
    var io = new IntersectionObserver(function (entries) {
      entries.forEach(function (entry) {
        if (entry.isIntersecting) {
          entry.target.classList.add('is-in');
          io.unobserve(entry.target);
        }
      });
    }, { rootMargin: '0px 0px -8% 0px', threshold: 0.08 });
    Array.prototype.forEach.call(reveals, function (el) { io.observe(el); });
  }
})();