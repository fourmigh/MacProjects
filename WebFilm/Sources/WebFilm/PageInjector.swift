import Foundation

/// 注入到网页里的 CSS / JS（从 Android 端 PageInjector 移植，桥接改为 WKScriptMessageHandler）。
enum PageInjector {
    /// 隐藏原站顶部导航、页脚、广告、PC 侧栏。
    private static let cssRules = [
        ".myci-header__top,.myci-header,.myci-header__bd{display:none!important}",
        "footer,.myci-footer,[class*=myci-foot]{display:none!important}",
        "[class~=ads],[class~=ad],[class*=iyads],[id*=iyads],ins.adsbygoogle{display:none!important}",
        ".col-lg-wide-25{display:none!important}",
        "body{padding-top:0!important}",
        "html,body{background:#0e0e12!important}",
    ].joined(separator: "\n")

    private static func jsQuote(_ value: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: [value], options: [])
        guard let data, let text = String(data: data, encoding: .utf8),
              text.count >= 2 else { return "\"\"" }
        return String(text.dropFirst().dropLast())
    }

    /// 每次导航前注入：告诉页面当前默认播放器。
    static func configScript(defaultPlayer: String) -> String {
        "window.__webfilmDefaultPlayer = \(jsQuote(defaultPlayer));"
    }

    /// 只注入样式，尽早执行以减少闪烁。
    static let injectCssJs: String = """
        (function () {
          if (document.getElementById('webfilm-style')) return;
          var style = document.createElement('style');
          style.id = 'webfilm-style';
          style.textContent = \(jsQuote(cssRules));
          var root = document.head || document.documentElement || document;
          root.appendChild(style);
        })();
    """

    /// 页面精简：隐藏公告条、下载 App 推广；target=_blank 改当前页打开；持续观察 DOM。
    static let injectJs: String = """
        (function () {
          if (!document.getElementById('webfilm-style')) {
            var style = document.createElement('style');
            style.id = 'webfilm-style';
            style.textContent = \(jsQuote(cssRules));
            var root = document.head || document.documentElement || document;
            root.appendChild(style);
          }
          try { window.open = function () { return null; }; } catch (e) {}
          if (window.__webfilmObserved) return;
          window.__webfilmObserved = true;

          var NOISE_RE = /^(公告通知|本站所有内容均聚合|请勿相信视频|下载\\s*APP|APP\\s*下载|下载客户端|手机客户端)/i;

          function hideNoise() {
            var paragraphs = document.querySelectorAll('p');
            for (var i = 0; i < paragraphs.length; i++) {
              var text = (paragraphs[i].textContent || '').trim();
              if (text.indexOf('公告通知') === 0) {
                var box = paragraphs[i].parentElement;
                if (box && box !== document.body && box.children.length <= 3) {
                  box.style.setProperty('display', 'none', 'important');
                } else {
                  paragraphs[i].style.setProperty('display', 'none', 'important');
                }
              }
            }

            var links = document.querySelectorAll('a, button');
            for (var j = 0; j < links.length; j++) {
              var el = links[j];
              var label = (el.textContent || '').trim();
              if (label && label.length < 40 && NOISE_RE.test(label)) {
                var parent = el.parentElement;
                if (parent && parent !== document.body &&
                    (parent.textContent || '').trim().length < 50 &&
                    parent.children.length <= 3) {
                  parent.style.setProperty('display', 'none', 'important');
                } else {
                  el.style.setProperty('display', 'none', 'important');
                }
              }
            }

            var targets = document.querySelectorAll('a[target="_blank"]');
            for (var k = 0; k < targets.length; k++) targets[k].target = '_self';

            var iframes = document.querySelectorAll('iframe[src*=iyads], iframe[src*="ad."]');
            for (var m = 0; m < iframes.length; m++) iframes[m].style.display = 'none';
          }

          hideNoise();
          var timer = 0;
          var observer = new MutationObserver(function () {
            if (timer) return;
            timer = setTimeout(function () { timer = 0; hideNoise(); }, 300);
          });
          observer.observe(document.documentElement, { childList: true, subtree: true });
        })();
    """

    /// 拦截网页里的播放链接（集数、线路、立即播放）。
    /// 默认播放器不是「App 内」时把目标交给宿主，并阻止网页自己初始化播放器。
    static let hookPlayJs: String = """
        (function () {
          if (window.__webfilmPlayHooked) return;
          window.__webfilmPlayHooked = true;

          function send(msg) {
            try { window.webkit.messageHandlers.webfilm.postMessage(msg); } catch (e) {}
          }

          function decodeAddress(raw) {
            if (!raw) return '';
            if (/^https?:\\/\\//i.test(raw)) return raw;
            var start = raw.indexOf('aHR0');
            var body = start >= 0 ? raw.substring(start) : raw;
            try {
              var text = atob(body);
              try { text = decodeURIComponent(text); } catch (e) {}
              return text;
            } catch (e) {
              return '';
            }
          }

          function findLine(id) {
            var list = window.temLineList || [];
            for (var i = 0; i < list.length; i++) {
              if (String(list[i].id) === String(id)) {
                return {
                  name: list[i].name || list[i].subTitle || '',
                  url: decodeAddress(list[i].file)
                };
              }
            }
            return null;
          }

          function closestLink(node) {
            while (node && node !== document) {
              if (node.tagName === 'A') {
                var href = node.getAttribute('href') || '';
                if (href.indexOf('/p/') >= 0) return node;
              }
              node = node.parentNode;
            }
            return null;
          }

          document.addEventListener('click', function (event) {
            if ((window.__webfilmDefaultPlayer || 'web') === 'web') return;
            var link = closestLink(event.target);
            if (!link) return;
            var href = link.getAttribute('href') || '';
            var match = href.match(/\\/p\\/(\\d+)\\/(\\d+)\\/(\\d+)/);
            if (!match) return;

            var line = findLine(match[3]);
            if (!line) {
              var currentId = (window.Iyplayer && window.Iyplayer.id) || 0;
              if (currentId) line = findLine(currentId);
            }

            event.preventDefault();
            event.stopPropagation();
            send({
              type: 'playClick',
              href: href,
              videoUrl: line ? line.url : '',
              episodeName: line ? line.name : ''
            });
          }, true);
        })();
    """

    /// 页面进入后台时暂停网页播放器。
    static let pauseWhenHiddenJs: String = """
        (function () {
          if (window.__webfilmPauseHook) return;
          window.__webfilmPauseHook = true;
          function pauseAll() {
            var nodes = document.querySelectorAll('video,audio');
            for (var i = 0; i < nodes.length; i++) {
              try { nodes[i].pause(); } catch (e) {}
            }
          }
          document.addEventListener('visibilitychange', function () {
            if (document.hidden) pauseAll();
          });
          window.addEventListener('pagehide', pauseAll);
        })();
    """

    /// 默认播放器不是「App 内」时禁用网页播放器，保留线路数据与集数列表。
    static let disableWebPlayerJs: String = """
        (function () {
          if ((window.__webfilmDefaultPlayer || 'web') === 'web') return;
          if (window.__webfilmNoPlayer) return;
          window.__webfilmNoPlayer = true;

          function disable() {
            var iframes = document.querySelectorAll(
              'iframe[src*="dxfbk"], iframe[src*="player"], .custom_player_box iframe, #custom_player_box iframe'
            );
            for (var i = 0; i < iframes.length; i++) {
              try { iframes[i].src = 'about:blank'; } catch (e) {}
              try { iframes[i].remove(); } catch (e) {}
            }
            var boxes = document.querySelectorAll(
              '.myci-player, .aliplayer-box, #custom_player_box'
            );
            for (var j = 0; j < boxes.length; j++) {
              boxes[j].style.setProperty('display', 'none', 'important');
            }
          }

          disable();
          try {
            HTMLMediaElement.prototype.play = function () {
              return Promise.resolve();
            };
          } catch (e) {}

          var timer = 0;
          new MutationObserver(function () {
            if (timer) return;
            timer = setTimeout(function () { timer = 0; disable(); }, 300);
          }).observe(document.documentElement, { childList: true, subtree: true });
        })();
    """

    /// 从播放页提取真实 m3u8。
    static let extractLinesJs: String = """
        (function () {
          function send(msg) {
            try { window.webkit.messageHandlers.webfilm.postMessage(msg); } catch (e) {}
          }
          try {
            function decodeAddress(raw) {
              if (!raw) return '';
              if (/^https?:\\/\\//i.test(raw)) return raw;
              var start = raw.indexOf('aHR0');
              var body = start >= 0 ? raw.substring(start) : raw;
              try {
                var text = atob(body);
                try { text = decodeURIComponent(text); } catch (e) {}
                return text;
              } catch (e) {
                return '';
              }
            }

            var result = [];
            var currentId = (window.Iyplayer && window.Iyplayer.id) || 0;
            var list = window.temLineList;
            if (list && list.length) {
              for (var i = 0; i < list.length; i++) {
                var item = list[i];
                var url = decodeAddress(item.file);
                if (url && /^https?:\\/\\//i.test(url)) {
                  result.push({
                    id: String(item.id),
                    name: item.name || item.subTitle || ('第' + (i + 1) + '集'),
                    url: url,
                    current: String(item.id) === String(currentId)
                  });
                }
              }
            }

            if (!result.length) {
              var html = String(window.temPlayRenderCode || '');
              var match = html.match(/url=([^'"&\\s]+)/);
              if (match) {
                var fallback = match[1];
                try { fallback = decodeURIComponent(fallback); } catch (e) {}
                if (/^https?:\\/\\//i.test(fallback)) {
                  result.push({ name: '默认线路', url: fallback, current: true });
                }
              }
            }

            send({ type: 'lines', json: JSON.stringify(result) });
          } catch (e) {
            send({ type: 'lines', json: '[]' });
          }
        })();
    """

    /// 读取页面标题，写入观看历史。
    static let extractMetaJs: String = """
        (function () {
          function send(msg) {
            try { window.webkit.messageHandlers.webfilm.postMessage(msg); } catch (e) {}
          }
          try {
            var og = document.querySelector('meta[property="og:image"]');
            var episode = '';
            try {
              if (window.Iyplayer && window.Iyplayer.name) episode = window.Iyplayer.name;
            } catch (e) {}
            if (!episode) {
              var active = document.querySelector('.myci-playlist__link.active, .myci-vodlist__link.active');
              if (active) episode = (active.textContent || '').trim();
            }
            send({
              type: 'meta',
              title: document.title || '',
              cover: og ? (og.getAttribute('content') || '') : '',
              episode: episode
            });
          } catch (e) {}
        })();
    """

    /// 播放页定时回传播放进度，10 秒一次，暂停时不回传。
    static let trackProgressJs: String = """
        (function () {
          if (window.__webfilmProgressTimer) return;
          window.__webfilmProgressTimer = true;
          var lastSent = 0;
          setInterval(function () {
            try {
              var videos = document.querySelectorAll('video');
              var video = null;
              for (var i = 0; i < videos.length; i++) {
                var candidate = videos[i];
                if (isFinite(candidate.duration) && candidate.duration > 0 && !candidate.paused) {
                  video = candidate;
                  break;
                }
              }
              if (!video) {
                for (var j = 0; j < videos.length; j++) {
                  if (isFinite(videos[j].duration) && videos[j].duration > 0) {
                    video = videos[j];
                    break;
                  }
                }
              }
              if (!video || !isFinite(video.duration) || video.duration <= 0) return;
              if (video.paused) return;

              var now = Date.now();
              if (now - lastSent < 10000) return;
              lastSent = now;

              var episode = '';
              try {
                if (window.Iyplayer && window.Iyplayer.name) episode = window.Iyplayer.name;
              } catch (e) {}
              window.webkit.messageHandlers.webfilm.postMessage({
                type: 'progress',
                positionMs: Math.round(video.currentTime * 1000),
                durationMs: Math.round(video.duration * 1000),
                episode: episode || ''
              });
            } catch (e) {}
          }, 5000);
        })();
    """

    /// 从历史继续播放时，等播放器初始化后跳到上次位置。
    static func seekScript(positionMs: Int64) -> String {
        let seconds = Double(positionMs) / 1000.0
        return """
            (function () {
              var target = \(seconds);
              var tries = 0;
              var timer = setInterval(function () {
                try {
                  var video = document.querySelector('video');
                  if (video && isFinite(video.duration) && video.duration > 0) {
                    if (Math.abs(video.currentTime - target) > 3) {
                      video.currentTime = target;
                    }
                    clearInterval(timer);
                  }
                } catch (e) {}
                if (++tries > 40) clearInterval(timer);
              }, 500);
            })();
        """
    }

    /// 读取原站导航，用于生成底部栏目。
    static let extractNavJs: String = """
        (function () {
          function send(msg) {
            try { window.webkit.messageHandlers.webfilm.postMessage(msg); } catch (e) {}
          }
          try {
            var seen = {};
            var result = [];
            var links = document.querySelectorAll(
              '.myci-header__menu a, .cms-seo006-h5-header a, .cms-seo006-pc-header a, .myci-header__menu li a'
            );
            for (var i = 0; i < links.length; i++) {
              var link = links[i];
              var href = link.getAttribute('href') || '';
              var name = (link.textContent || '').trim();
              if (!href || !name) continue;
              if (href.indexOf('javascript') === 0 || href === '#' || href.indexOf('#') === 0) continue;

              var path = href;
              if (/^https?:\\/\\//i.test(href)) {
                try {
                  var parsed = new URL(href);
                  if (parsed.host !== location.host) continue;
                  path = parsed.pathname + parsed.search;
                } catch (e) {
                  continue;
                }
              }
              if (path.charAt(0) !== '/') continue;
              if (seen[path]) continue;
              seen[path] = 1;
              result.push({ name: name, path: path });
            }
            send({ type: 'nav', json: JSON.stringify(result) });
          } catch (e) {
            send({ type: 'nav', json: '[]' });
          }
        })();
    """

    static let pauseVideosJs: String = """
        (function () {
          var vs = document.querySelectorAll('video');
          for (var i = 0; i < vs.length; i++) {
            try { vs[i].pause(); } catch (e) {}
          }
        })();
    """

    static func contentBottomInsetScript(dp: Float) -> String {
        if dp > 0 {
            return "(function(){if(document.body){document.body.style.setProperty('padding-bottom','\(dp)px','important');}})();"
        }
        return "(function(){if(document.body){document.body.style.removeProperty('padding-bottom');}})();"
    }
}
