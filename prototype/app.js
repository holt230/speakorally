(() => {
  'use strict';
  const $ = id => document.getElementById(id);
  const $$ = selector => Array.from(document.querySelectorAll(selector));
  const storageKey = 'speakorally.prototype.v1';
  const pageLabels = { home: '语音输入', history: '历史记录', dictionary: '个人词典', settings: '偏好设置' };
  const styleLabels = { natural: '自然整理', verbatim: '保留原话', concise: '简洁表达' };
  const examples = {
    chat: {
      name: '日常沟通', duration: '约 9 秒', hint: '去掉口头禅，保留明确的口头纠正。',
      raw: '那个，我们明天两点，不，三点见吧，还是老地方。嗯，到了给我发个消息。',
      natural: '我们明天三点在老地方见吧，到了给我发个消息。',
      verbatim: '那个，我们明天两点，不，三点见吧，还是老地方。嗯，到了给我发个消息。',
      concise: '明天三点，老地方见。到了给我发消息。'
    },
    work: {
      name: '工作安排', duration: '约 12 秒', hint: '按原来的先后顺序，整理成任务列表。',
      raw: '嗯，明天要做三件事，先确认一下需求，然后，然后过一下原型，最后把排期发给大家，就这三件。',
      natural: '明天要做三件事：\n1. 确认需求。\n2. 过一遍原型。\n3. 把排期发给大家。',
      verbatim: '嗯，明天要做三件事，先确认一下需求，然后，然后过一下原型，最后把排期发给大家，就这三件。',
      concise: '明日安排：\n1. 确认需求。\n2. 评审原型。\n3. 同步排期。'
    },
    code: {
      name: '开发协作', duration: '约 11 秒', hint: '应用个人词典中的术语和标准写法。',
      raw: '那个，把 type script 的 type check 跑一下，然后看一下 a p i 的 timeout，啊，改成三十秒。',
      natural: '把 type script 的 type check 跑一下，再把 a p i 的超时设为 30 秒。',
      verbatim: '那个，把 type script 的 type check 跑一下，然后看一下 a p i 的 timeout，啊，改成三十秒。',
      concise: '运行 type script 的 type check，将 a p i 超时设为 30 秒。'
    }
  };
  const defaultTerms = [
    { id: 'term-typescript', word: 'TypeScript', aliases: ['type script', '泰普斯克里普特'] },
    { id: 'term-api', word: 'API', aliases: ['a p i'] },
    { id: 'term-speakorally', word: 'SpeakOrally', aliases: ['speak orally'] }
  ];
  let storageAvailable = true;
  let storageWarningShown = false;
  function readData() {
    const defaults = { version: 1, terms: defaultTerms.map(t => ({ ...t, aliases: [...t.aliases] })), history: [], settings: { style: 'natural', theme: 'system', mode: 'toggle', saveHistory: true, autoInsert: true } };
    try {
      const saved = JSON.parse(localStorage.getItem(storageKey) || 'null');
      if (!saved || saved.version !== 1) return defaults;
      const settings = saved.settings || {};
      defaults.settings = {
        style: Object.hasOwn(styleLabels, settings.style) ? settings.style : 'natural',
        theme: ['system', 'light', 'dark'].includes(settings.theme) ? settings.theme : 'system',
        mode: settings.mode === 'hold' ? 'hold' : 'toggle',
        saveHistory: settings.saveHistory !== false,
        autoInsert: settings.autoInsert !== false
      };
      if (Array.isArray(saved.terms)) defaults.terms = saved.terms.filter(t => t && typeof t.id === 'string' && typeof t.word === 'string' && t.word.trim() && Array.isArray(t.aliases) && t.aliases.every(a => typeof a === 'string' && a.trim()));
      if (Array.isArray(saved.history)) defaults.history = saved.history.filter(r => r && typeof r.id === 'string' && typeof r.raw === 'string' && typeof r.text === 'string' && Object.hasOwn(examples, r.scenario) && typeof r.style === 'string' && Number.isFinite(r.time));
      return defaults;
    } catch (_) {
      storageAvailable = false;
      return defaults;
    }
  }
  const data = readData();
  let scenario = 'chat';
  let phase = 'idle';
  let session = null;
  let completed = null;
  let sequence = 0;
  let timer = null;
  let completionTimer = null;
  let toastTimer = null;
  let startedAt = 0;
  let editingTermId = null;
  let detailRecordId = null;
  let pendingConfirmation = null;
  let holdPressed = false;
  const esc = value => String(value).replace(/[&<>"']/g, char => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[char]));
  const icon = name => '<svg class="icon" aria-hidden="true"><use href="#i-' + name + '"/></svg>';
  const uid = () => typeof crypto.randomUUID === 'function' ? crypto.randomUUID() : Date.now().toString(36) + Math.random().toString(36).slice(2);
  const announce = text => { $('announcer').textContent = text; };
  function toast(text) {
    clearTimeout(toastTimer);
    $('toast').textContent = text;
    $('toast').hidden = false;
    toastTimer = setTimeout(() => { $('toast').hidden = true; }, 3500);
  }
  function updateStorageStatus() {
    const el = document.querySelector('.saved-indicator');
    if (!storageAvailable) el.textContent = '本地存储不可用，本次仅保留在页面';
  }
  function persist() {
    try {
      localStorage.setItem(storageKey, JSON.stringify(data));
      storageAvailable = true;
      document.querySelector('.saved-indicator').innerHTML = icon('check') + '偏好自动保存在本机';
    } catch (_) {
      storageAvailable = false;
      updateStorageStatus();
      if (!storageWarningShown) {
        storageWarningShown = true;
        toast('浏览器未能保存数据，本次操作暂留在页面中。');
      }
    }
  }
  function openDialog(id) {
    const dialog = $(id);
    if (!dialog.open) dialog.showModal();
  }
  function closeDialog(id) { $(id).close(); }
  $$('[data-close]').forEach(button => button.addEventListener('click', () => button.closest('dialog').close()));
  $$('dialog').forEach(dialog => {
    dialog.addEventListener('click', event => {
      if (event.target !== dialog) return;
      const rect = dialog.getBoundingClientRect();
      if (event.clientX < rect.left || event.clientX > rect.right || event.clientY < rect.top || event.clientY > rect.bottom) dialog.close();
    });
  });
  function confirmAction(title, description, action, label = '确认删除') {
    $('confirmTitle').textContent = title;
    $('confirmText').textContent = description;
    $('confirmAction').textContent = label;
    pendingConfirmation = action;
    openDialog('confirmDialog');
  }
  $('confirmAction').addEventListener('click', () => {
    const action = pendingConfirmation;
    pendingConfirmation = null;
    closeDialog('confirmDialog');
    if (action) action();
  });
  $('confirmDialog').addEventListener('close', () => { pendingConfirmation = null; });

  function currentPage() {
    const key = location.hash.slice(1);
    return Object.hasOwn(pageLabels, key) ? key : 'home';
  }
  function renderPage(moveFocus = false) {
    const page = currentPage();
    $$('.page').forEach(el => { el.hidden = el.id !== 'page-' + page; });
    $$('[data-page]').forEach(el => {
      if (el.dataset.page === page) el.setAttribute('aria-current', 'page');
      else el.removeAttribute('aria-current');
    });
    $('pageName').textContent = pageLabels[page];
    document.title = pageLabels[page] + ' · SpeakOrally';
    if (page === 'history') renderHistory();
    if (page === 'dictionary') renderDictionary();
    if (moveFocus) {
      $('main').focus({ preventScroll: true });
      window.scrollTo({ top: 0, behavior: 'auto' });
    }
  }
  function navigate(page) {
    if (currentPage() === page) renderPage();
    else location.hash = page;
  }
  window.addEventListener('hashchange', () => renderPage(true));
  document.querySelector('.skip-link').addEventListener('click', event => {
    event.preventDefault();
    $('main').focus();
  });
  const systemTheme = window.matchMedia('(prefers-color-scheme: dark)');
  function applyTheme() {
    document.documentElement.dataset.theme = data.settings.theme === 'system' ? (systemTheme.matches ? 'dark' : 'light') : data.settings.theme;
  }
  systemTheme.addEventListener('change', applyTheme);
  function syncSettings() {
    $('homeStyle').value = data.settings.style;
    $('settingsStyle').value = data.settings.style;
    $('recordingMode').value = data.settings.mode;
    $('themeSelect').value = data.settings.theme;
    $('saveHistory').setAttribute('aria-checked', String(data.settings.saveHistory));
    $('autoInsert').setAttribute('aria-checked', String(data.settings.autoInsert));
    $('triggerHint').textContent = data.settings.mode === 'hold'
      ? '按住快捷键说话，松开后整理。演示按钮使用点按。'
      : '点按开始，再按一次结束。也可以使用快捷键。';
    $('guideTriggerDescription').textContent = data.settings.mode === 'hold'
      ? '按住 ⌥ Space 说话，松开后结束。Esc 可取消。'
      : '按 ⌥ Space 开始，再按一次结束。Esc 可取消。';
    $('guideFinishDescription').textContent = data.settings.autoInsert
      ? '原位置有效时自动填入；位置发生变化时保留文字，供手动复制。'
      : '整理完成后可复制，或点击「填入输入框」。位置变化时提供手动复制。';
    if (!completed) $('targetState').textContent = data.settings.autoInsert
      ? '结束后自动填入，也可以继续编辑。'
      : '自动填入已关闭，整理后可手动填入。';
    applyTheme();
  }
  function clearResult(message) {
    completed = null;
    $('resultText').innerHTML = '<span class="result-placeholder">结束演示后，整理结果会显示在这里。</span>';
    $('resultStatus').textContent = message || '等待开始演示';
    $('copyResult').disabled = true;
    $('insertButton').disabled = true;
    $('insertButton').innerHTML = '填入输入框' + icon('arrow');
    $('targetState').textContent = data.settings.autoInsert
      ? '结束后自动填入，也可以继续编辑。'
      : '自动填入已关闭，整理后可手动填入。';
  }
  function busy() { return phase === 'recording' || phase === 'processing'; }
  function renderSample() {
    const item = examples[scenario];
    $('rawText').textContent = item.raw;
    $('scenarioDuration').textContent = item.duration;
    $('exampleHint').textContent = item.hint;
    $$('[data-scenario]').forEach(button => {
      const selected = button.dataset.scenario === scenario;
      button.setAttribute('aria-selected', String(selected));
      button.tabIndex = selected ? 0 : -1;
    });
    $('examplePanel').setAttribute('aria-labelledby', 'tab-' + scenario);
  }
  function chooseScenario(next, focusTab = false) {
    if (busy()) return;
    dismissCapture();
    scenario = next;
    clearResult();
    renderSample();
    if (focusTab) $('tab-' + scenario).focus();
  }
  $$('[data-scenario]').forEach(button => {
    button.addEventListener('click', () => chooseScenario(button.dataset.scenario));
    button.addEventListener('keydown', event => {
      if (!['ArrowLeft', 'ArrowRight', 'Home', 'End'].includes(event.key) || busy()) return;
      event.preventDefault();
      const list = Object.keys(examples);
      let index = list.indexOf(scenario);
      if (event.key === 'Home') index = 0;
      else if (event.key === 'End') index = list.length - 1;
      else index = (index + (event.key === 'ArrowRight' ? 1 : -1) + list.length) % list.length;
      chooseScenario(list[index], true);
    });
  });
  function setStyle(value) {
    if (busy()) return;
    dismissCapture();
    data.settings.style = value;
    syncSettings();
    clearResult('风格已更新，重新体验即可看到效果');
    persist();
  }
  $('homeStyle').addEventListener('change', event => setStyle(event.target.value));
  $('settingsStyle').addEventListener('change', event => setStyle(event.target.value));
  $('recordingMode').addEventListener('change', event => {
    data.settings.mode = event.target.value;
    syncSettings();
    persist();
  });
  $('autoInsert').addEventListener('click', () => {
    data.settings.autoInsert = !data.settings.autoInsert;
    syncSettings();
    persist();
    toast(data.settings.autoInsert ? '已开启整理后自动填入。' : '已关闭自动填入，可手动复制或填入。');
  });
  $('themeSelect').addEventListener('change', event => {
    data.settings.theme = event.target.value;
    applyTheme();
    persist();
  });
  $('saveHistory').addEventListener('click', () => {
    data.settings.saveHistory = !data.settings.saveHistory;
    syncSettings();
    persist();
    renderHistory();
    toast(data.settings.saveHistory ? '后续演示将保存到本地历史。' : '已关闭历史保存，已有记录保持不变。');
  });

  function applyDictionary(text) {
    const terms = [];
    const mapping = new Map();
    data.terms.forEach(term => term.aliases.forEach(alias => {
      const normalized = alias.toLocaleLowerCase();
      if (!mapping.has(normalized) && alias.trim()) {
        mapping.set(normalized, term.word);
        terms.push(alias);
      }
    }));
    if (!terms.length) return text;
    terms.sort((a, b) => b.length - a.length);
    const regexEscape = value => value.replace(/[.*+?^$()|[\]\\]/g, '\\$&');
    const pattern = terms.map(term => (/^[a-z0-9_]/i.test(term) ? '\\b' : '') + regexEscape(term) + (/[a-z0-9_]$/i.test(term) ? '\\b' : '')).join('|');
    return text.replace(new RegExp(pattern, 'gi'), match => mapping.get(match.toLocaleLowerCase()) || match)
      .replace(/([\u3400-\u9fff])[\t ]+(?=[\u3400-\u9fff])/g, '$1');
  }
  function lockControls() {
    const locked = busy();
    $$('[data-scenario]').forEach(button => { button.disabled = locked; });
    $('homeStyle').disabled = locked;
    $('settingsStyle').disabled = locked;
    $('recordingMode').disabled = locked;
    $('autoInsert').disabled = locked;
    $('insertButton').disabled = locked || !completed || completed.inserted;
    $('startButton').disabled = phase === 'processing';
    $('startButton').querySelector('span').textContent = phase === 'recording' ? '结束并整理' : phase === 'processing' ? '正在整理…' : '开始演示';
    $('homeStatus').dataset.state = phase;
    $('homeStatusText').textContent = {
      idle: '示例已就绪',
      recording: '正在聆听 · 演示',
      processing: '正在整理',
      error: '原话已保留',
      focus: '等待手动复制'
    }[phase];
  }
  function resetTimers() {
    clearInterval(timer);
    clearTimeout(completionTimer);
    timer = null;
    completionTimer = null;
  }
  function updateTime() {
    const seconds = Math.floor((Date.now() - startedAt) / 1000);
    $('captureTime').textContent = String(Math.floor(seconds / 60)).padStart(2, '0') + ':' + String(seconds % 60).padStart(2, '0');
    if (seconds >= 120 && phase === 'recording') finishRecording();
  }
  function showCapture(state) {
    $('captureBar').hidden = false;
    $('captureBar').dataset.state = state;
    $('captureAction').disabled = state === 'processing';
    $('captureTime').hidden = state === 'error' || state === 'focus';
    if (state === 'recording') {
      $('captureTitle').textContent = '正在聆听';
      $('captureSubtitle').textContent = '示例演示';
      $('captureAction').innerHTML = icon('stop') + '<span>结束并整理</span>';
    } else if (state === 'processing') {
      $('captureTitle').textContent = '正在整理';
      $('captureSubtitle').textContent = '正在演示预置结果';
      $('captureAction').innerHTML = '<span>整理中…</span>';
    } else if (state === 'error') {
      $('captureTitle').textContent = '整理暂时不可用';
      $('captureSubtitle').textContent = '原话已保留，可复制或重试';
      $('captureAction').innerHTML = '<span>重试整理</span>';
    } else if (state === 'focus') {
      $('captureTitle').textContent = '输入位置变了';
      $('captureSubtitle').textContent = '文字已保留，请手动粘贴';
      $('captureAction').innerHTML = icon('copy') + '<span>复制文字</span>';
    }
    lockControls();
  }
  function startRecording() {
    if (phase === 'recording') { finishRecording(); return; }
    if (phase === 'processing') return;
    resetTimers();
    if (currentPage() !== 'home') navigate('home');
    const id = ++sequence;
    const target = $('targetInput');
    session = {
      id, scenario, style: data.settings.style, condition: $('demoCondition').value,
      raw: examples[scenario].raw, recordId: null,
      targetValue: target.value, selectionStart: target.selectionStart, selectionEnd: target.selectionEnd
    };
    clearResult('演示中，结束后显示整理结果');
    phase = 'recording';
    startedAt = Date.now();
    updateTime();
    showCapture('recording');
    timer = setInterval(updateTime, 250);
    announce('已开始示例演示，不会访问麦克风。点击结束并整理，或按 Esc 取消。');
  }
  function recordSession(text, rawFallback = false) {
    if (!session) return;
    const record = {
      id: session.recordId || uid(), scenario: session.scenario, raw: session.raw, text,
      style: rawFallback ? '原话 · 整理失败' : styleLabels[session.style], time: Date.now()
    };
    const index = data.history.findIndex(item => item.id === session.recordId);
    if (index >= 0) data.history[index] = { ...record, time: data.history[index].time };
    else if (data.settings.saveHistory) {
      data.history.unshift(record);
      session.recordId = record.id;
    } else return;
    persist();
    renderHistory();
  }
  function renderCompleted(text, rawFallback) {
    completed = { text, rawFallback, inserted: false, condition: session.condition };
    $('resultText').textContent = text;
    $('resultStatus').textContent = rawFallback ? '未整理 · 原话已保留' : styleLabels[session.style] + ' · 预置结果';
    $('copyResult').disabled = false;
    $('insertButton').disabled = false;
    $('insertButton').innerHTML = (rawFallback ? '填入原话' : '填入输入框') + icon('arrow');
  }
  function targetHasChanged() {
    if (!session) return false;
    const target = $('targetInput');
    return currentPage() !== 'home' || document.hidden || target.value !== session.targetValue ||
      target.selectionStart !== session.selectionStart ||
      target.selectionEnd !== session.selectionEnd;
  }
  function finishRecording(retry = false) {
    if (phase !== 'recording' && !(retry && phase === 'error')) return;
    clearInterval(timer);
    timer = null;
    phase = 'processing';
    showCapture('processing');
    $('resultStatus').textContent = '正在演示整理过程…';
    const id = session.id;
    completionTimer = setTimeout(() => {
      if (!session || id !== sequence || id !== session.id) return;
      if (session.condition === 'network' && !retry) {
        phase = 'error';
        renderCompleted(session.raw, true);
        recordSession(session.raw, true);
        showCapture('error');
        $('targetState').textContent = '整理暂时不可用，原话已保留，尚未填入。';
        announce('模拟网络中断。原始转写已保留，可以复制或重试整理。');
        return;
      }
      const text = applyDictionary(examples[session.scenario][session.style]);
      renderCompleted(text, false);
      recordSession(text, false);
      phase = 'idle';
      if (session.condition === 'focus' || targetHasChanged()) {
        completed.condition = 'focus';
        phase = 'focus';
        showCapture('focus');
        $('targetState').textContent = '输入内容或位置已变化，结果已保留，尚未填入。';
        announce('输入位置发生变化，未写入任何内容。可以复制整理结果。');
      } else {
        $('captureBar').hidden = true;
        lockControls();
        if (data.settings.autoInsert) insertCompleted(true);
        else {
          $('targetState').textContent = '整理完成，点击「填入输入框」或复制结果。';
          announce('整理完成，可以手动填入或复制结果。');
          toast('整理完成，可手动填入或复制。');
        }
      }
    }, 900);
  }
  function dismissCapture() {
    resetTimers();
    sequence++;
    session = null;
    phase = 'idle';
    holdPressed = false;
    $('captureBar').hidden = true;
    lockControls();
  }
  function cancelCapture() {
    const hadResult = !!completed;
    dismissCapture();
    if (!hadResult) clearResult('本次演示已取消，没有新增记录');
    announce(hadResult ? '提示已关闭，文字仍然保留。' : '演示已取消。');
  }
  $('startButton').addEventListener('click', startRecording);
  $('cancelCapture').addEventListener('click', cancelCapture);
  $('captureAction').addEventListener('click', () => {
    if (phase === 'recording') finishRecording();
    else if (phase === 'error') finishRecording(true);
    else if (phase === 'focus' && completed) copyText(completed.text);
  });
  $('copyResult').addEventListener('click', () => { if (completed) copyText(completed.text); });
  function insertCompleted(automatic = false) {
    if (!completed || completed.inserted || busy()) return false;
    const target = $('targetInput');
    if (completed.condition === 'focus' || (automatic && targetHasChanged())) {
      completed.condition = 'focus';
      phase = 'focus';
      showCapture('focus');
      $('targetState').textContent = '输入位置已变化，结果已保留，尚未填入。';
      announce('输入位置变化，未写入任何内容。请复制文字后手动粘贴。');
      return false;
    }
    const text = completed.text;
    const start = automatic && session ? session.selectionStart : target.selectionStart;
    const end = automatic && session ? session.selectionEnd : target.selectionEnd;
    target.setRangeText(text, start, end, 'end');
    target.dispatchEvent(new Event('input', { bubbles: true }));
    completed.inserted = true;
    $('insertButton').disabled = true;
    $('insertButton').innerHTML = icon('check') + '已填入演示框';
    $('targetState').textContent = '已填入，可以继续编辑。不会自动发送。';
    phase = 'idle';
    $('captureBar').hidden = true;
    lockControls();
    target.classList.add('filled');
    setTimeout(() => target.classList.remove('filled'), 1400);
    target.focus({ preventScroll: true });
    target.scrollIntoView({ block: 'nearest', behavior: 'auto' });
    announce('已填入页面内演示框，可以继续编辑。');
    toast('已填入演示输入框。');
    return true;
  }
  $('insertButton').addEventListener('click', () => insertCompleted());
  async function copyText(text) {
    try {
      if (!navigator.clipboard || !navigator.clipboard.writeText) throw new Error('Clipboard unavailable');
      await navigator.clipboard.writeText(text);
      toast('已复制到剪贴板。');
    } catch (_) {
      $('copyFallback').value = text;
      openDialog('copyDialog');
      $('copyFallback').focus();
      $('copyFallback').select();
    }
  }
  document.addEventListener('keydown', event => {
    if (document.querySelector('dialog[open]')) return;
    if (event.key === 'Escape' && phase !== 'idle') { event.preventDefault(); cancelCapture(); return; }
    if (event.altKey && !event.ctrlKey && !event.metaKey && event.code === 'Space') {
      event.preventDefault();
      if (event.repeat) return;
      if (data.settings.mode === 'hold') {
        if (!busy()) {
          holdPressed = true;
          startRecording();
        }
      } else startRecording();
    }
  });
  document.addEventListener('keyup', event => {
    if (holdPressed && (event.code === 'Space' || event.key === 'Alt')) {
      holdPressed = false;
      if (phase === 'recording') finishRecording();
    }
  });
  window.addEventListener('blur', () => {
    if (holdPressed && phase === 'recording') {
      holdPressed = false;
      cancelCapture();
    }
  });
  document.addEventListener('visibilitychange', () => {
    if (document.hidden && phase === 'recording') cancelCapture();
  });

  function formatTime(time) {
    return new Intl.DateTimeFormat('zh-CN', { timeZone: 'Asia/Shanghai', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', hour12: false }).format(new Date(time));
  }
  function emptyState(symbol, title, detail, action) {
    return '<div class="empty-state"><span class="tile-icon">' + icon(symbol) + '</span><h2>' + esc(title) + '</h2><p>' + esc(detail) + '</p>' + (action || '') + '</div>';
  }
  function renderHistory() {
    const query = $('historySearch').value.trim().toLocaleLowerCase();
    const items = data.history.filter(record => (record.text + ' ' + record.raw).toLocaleLowerCase().includes(query));
    $('historyList').classList.toggle('has-records', items.length > 0);
    $('historyCount').textContent = String(data.history.length);
    $('historyTotal').textContent = query ? items.length + ' 条匹配' : data.history.length + ' 条记录';
    $('clearHistory').disabled = data.history.length === 0;
    $('historyPrivacyNote').textContent = data.settings.saveHistory ? '这里仅保存本原型的演示文字，存放于当前浏览器，不包含音频。' : '历史保存已关闭，新演示不会加入列表。已有记录可以手动清空。';
    if (!items.length) {
      $('historyList').innerHTML = query
        ? emptyState('search', '没有匹配的记录', '换个关键词，或清除搜索查看全部记录。', '<button class="button secondary" data-reset-history-search>清除搜索</button>')
        : emptyState('wave', '暂无历史记录', data.settings.saveHistory ? '完成一次示例演示后，可以在这里回看原话和整理结果。' : '历史保存已关闭。可在偏好设置中重新开启。', '<button class="button primary" data-history-start>' + (data.settings.saveHistory ? '开始演示' : '打开偏好设置') + icon('arrow') + '</button>');
      return;
    }
    $('historyList').innerHTML = items.map(record =>
      '<button class="history-card" data-record="' + esc(record.id) + '"><span class="history-card-header"><span class="subtle-badge">演示</span><span>' + esc(examples[record.scenario].name) + '</span><time datetime="' + new Date(record.time).toISOString() + '">' + esc(formatTime(record.time)) + '</time></span><p>' + esc(record.text) + '</p><span class="history-card-footer"><span>' + esc(record.style) + ' · ' + Array.from(record.text.replace(/\s/g, '')).length + ' 个字符</span><span>查看原话与结果 ' + icon('arrow') + '</span></span></button>'
    ).join('');
  }
  $('historySearch').addEventListener('input', renderHistory);
  $('historyList').addEventListener('click', event => {
    const recordButton = event.target.closest('[data-record]');
    if (recordButton) { showRecord(recordButton.dataset.record); return; }
    if (event.target.closest('[data-reset-history-search]')) { $('historySearch').value = ''; renderHistory(); $('historySearch').focus(); }
    if (event.target.closest('[data-history-start]')) navigate(data.settings.saveHistory ? 'home' : 'settings');
  });
  function showRecord(id) {
    const record = data.history.find(item => item.id === id);
    if (!record) return;
    detailRecordId = id;
    $('detailMeta').textContent = examples[record.scenario].name + ' · 演示 · ' + formatTime(record.time);
    $('detailRaw').textContent = record.raw;
    $('detailResult').textContent = record.text;
    openDialog('detailDialog');
  }
  $('copyRecord').addEventListener('click', () => {
    const record = data.history.find(item => item.id === detailRecordId);
    if (record) copyText(record.text);
  });
  $('deleteRecord').addEventListener('click', () => {
    const id = detailRecordId;
    confirmAction('删除这条记录？', '只删除此浏览器内的这条演示历史，已填入输入框的文字不会改变。', () => {
      data.history = data.history.filter(item => item.id !== id);
      persist();
      closeDialog('detailDialog');
      renderHistory();
      toast('这条记录已删除。');
    });
  });
  $('clearHistory').addEventListener('click', () => {
    if (!data.history.length) return;
    confirmAction('清空演示记录？', '将删除此浏览器内的 ' + data.history.length + ' 条演示历史，此操作无法撤销。词典和偏好会保留。', () => {
      data.history = [];
      persist();
      renderHistory();
      toast('演示记录已清空。');
    }, '确认清空');
  });

  function renderDictionary() {
    const query = $('dictionarySearch').value.trim().toLocaleLowerCase();
    const terms = data.terms.filter(term => (term.word + ' ' + term.aliases.join(' ')).toLocaleLowerCase().includes(query));
    $('dictionaryTotal').textContent = query ? terms.length + ' 条匹配' : data.terms.length + ' 个词条';
    if (!terms.length) {
      $('dictionaryList').innerHTML = emptyState(query ? 'search' : 'book', query ? '没有匹配的词条' : '暂无词条', query ? '试试标准写法或容易听错的说法。' : '添加经常使用的人名、产品名和专业术语。', query ? '<button class="button secondary" data-reset-dictionary-search>清除搜索</button>' : '<button class="button primary" data-new-term>添加词条</button>');
      return;
    }
    $('dictionaryList').innerHTML = terms.map(term =>
      '<div class="dictionary-row"><span class="term-word">' + esc(term.word) + '</span><div class="term-aliases">' + term.aliases.map(alias => '<span class="term-alias">' + esc(alias) + '</span>').join('') + '</div><div class="row-actions"><button class="icon-button" data-edit-term="' + esc(term.id) + '" aria-label="编辑 ' + esc(term.word) + '">' + icon('pencil') + '</button><button class="icon-button" data-delete-term="' + esc(term.id) + '" aria-label="删除 ' + esc(term.word) + '">' + icon('trash') + '</button></div></div>'
    ).join('');
  }
  function editTerm(id = null) {
    const term = data.terms.find(item => item.id === id);
    editingTermId = term ? term.id : null;
    $('termDialogTitle').textContent = term ? '编辑词条' : '添加词条';
    $('termCanonical').value = term ? term.word : '';
    $('termAliases').value = term ? term.aliases.join('，') : '';
    $('termError').textContent = '';
    openDialog('termDialog');
    $('termCanonical').focus();
  }
  $('addTerm').addEventListener('click', () => editTerm());
  $('dictionarySearch').addEventListener('input', renderDictionary);
  $('dictionaryList').addEventListener('click', event => {
    const edit = event.target.closest('[data-edit-term]');
    const remove = event.target.closest('[data-delete-term]');
    if (edit) editTerm(edit.dataset.editTerm);
    else if (remove) {
      const term = data.terms.find(item => item.id === remove.dataset.deleteTerm);
      if (term) confirmAction('删除这个词条？', '将从个人词典移除“' + term.word + '”。已生成的历史结果保持不变。', () => {
        data.terms = data.terms.filter(item => item.id !== term.id);
        persist();
        renderDictionary();
        toast('词条已删除，下次演示生效。');
      });
    } else if (event.target.closest('[data-new-term]')) editTerm();
    else if (event.target.closest('[data-reset-dictionary-search]')) {
      $('dictionarySearch').value = '';
      renderDictionary();
      $('dictionarySearch').focus();
    }
  });
  $('termForm').addEventListener('submit', event => {
    event.preventDefault();
    const word = $('termCanonical').value.trim();
    const aliases = Array.from(new Set($('termAliases').value.split(/[,，;；\n]/).map(value => value.trim()).filter(Boolean)));
    if (!word || !aliases.length) { $('termError').textContent = '请填写标准写法和至少一种容易听错的说法。'; return; }
    const otherTerms = data.terms.filter(term => term.id !== editingTermId);
    if (otherTerms.some(term => term.word.toLocaleLowerCase() === word.toLocaleLowerCase())) {
      $('termError').textContent = '这个标准写法已经存在，可以编辑原词条。';
      $('termCanonical').focus();
      return;
    }
    const conflict = otherTerms.find(term => term.aliases.some(alias => aliases.some(value => value.toLocaleLowerCase() === alias.toLocaleLowerCase())));
    if (conflict) {
      $('termError').textContent = '某个容易听错的说法已属于“' + conflict.word + '”，请调整后保存。';
      $('termAliases').focus();
      return;
    }
    const term = { id: editingTermId || uid(), word, aliases };
    const index = data.terms.findIndex(item => item.id === editingTermId);
    if (index >= 0) data.terms[index] = term;
    else data.terms.unshift(term);
    persist();
    $('dictionarySearch').value = '';
    renderDictionary();
    closeDialog('termDialog');
    toast('词条已保存，将在下次演示中应用。');
  });

  $$('[data-guide]').forEach(button => button.addEventListener('click', () => openDialog('guideDialog')));
  $('aboutButton').addEventListener('click', () => openDialog('aboutDialog'));
  $('modelShortcut').addEventListener('click', () => openDialog('modelDialog'));
  $('modelDetails').addEventListener('click', () => openDialog('modelDialog'));
  $('dictionaryShortcut').addEventListener('click', () => navigate('dictionary'));
  $('guideTry').addEventListener('click', () => {
    closeDialog('guideDialog');
    navigate('home');
    if (!busy()) startRecording();
  });
  $('aboutTry').addEventListener('click', () => {
    closeDialog('aboutDialog');
    if (busy()) cancelCapture();
    navigate('home');
    startRecording();
  });

  syncSettings();
  renderSample();
  renderHistory();
  renderDictionary();
  renderPage();
  updateStorageStatus();
  if (!storageAvailable) {
    storageWarningShown = true;
    toast('本地存储不可用，本次操作仅保留在页面中。');
  }
})();
