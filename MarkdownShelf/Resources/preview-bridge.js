/**
 * Tells the app what the preview looks like. The page runs in another process,
 * so the app cannot measure it directly: this script sends the layout whenever
 * it changes and says when the reader scrolls.
 *
 * It runs in a script world of its own. The document's scripts cannot call it
 * or see it. MPPreviewView replaces the two placeholders before each load.
 */
(function () {
    var handler = window.webkit.messageHandlers.preview;
    var referencePoints = function () {
        var points = /*REFERENCE_POINTS*/null;
        return points || {ys: [], kinds: []};
    };
    // Where the app last put the page. Any other position is the reader's.
    var expectedY = 0;
    var lastHeight = 0;
    var scrolling = false;
    var scrollEndTimer = null;
    var layoutTimer = null;

    function contentHeight() {
        var root = document.documentElement;
        return Math.max(root ? root.scrollHeight : 0,
                        document.body ? document.body.scrollHeight : 0);
    }

    function position() {
        return {y: window.scrollY, height: contentHeight(),
                visible: window.innerHeight};
    }

    function sendLayout() {
        clearTimeout(layoutTimer);
        layoutTimer = null;
        var message = position();
        var points = referencePoints();
        message.type = 'layout';
        message.ys = points.ys;
        message.kinds = points.kinds;
        message.background = document.body
            ? getComputedStyle(document.body).backgroundColor : '';
        lastHeight = message.height;
        handler.postMessage(message);
    }

    function layoutSoon() {
        if (layoutTimer === null)
            layoutTimer = setTimeout(sendLayout, 0);
    }

    function send(type) {
        var message = position();
        message.type = type;
        handler.postMessage(message);
    }

    function endScroll() {
        scrolling = false;
        expectedY = window.scrollY;
        send('scrollEnd');
    }

    function scrollTo(y) {
        window.scrollTo(0, y);
        expectedY = window.scrollY;
    }

    window.previewScrollTo = scrollTo;
    window.previewSendLayout = sendLayout;

    window.addEventListener('scroll', function () {
        // A page that got shorter moves by itself.
        var resized = contentHeight() !== lastHeight;
        if (!scrolling && (resized || Math.abs(window.scrollY - expectedY) < 1.5)) {
            expectedY = window.scrollY;
            send('position');
            if (resized) layoutSoon();
            return;
        }
        if (!scrolling) {
            scrolling = true;
            send('scrollStart');
        }
        send('scroll');
        clearTimeout(scrollEndTimer);
        scrollEndTimer = setTimeout(endScroll, 150);
    }, {passive: true});

    // The app's own scripts in the page's world announce a change they made.
    document.addEventListener('preview-updated', function () {
        expectedY = window.scrollY;
        sendLayout();
    });

    window.addEventListener('resize', layoutSoon);
    window.addEventListener('load', sendLayout);
    if (window.ResizeObserver) {
        var observer = new ResizeObserver(layoutSoon);
        observer.observe(document.documentElement);
        if (document.body) observer.observe(document.body);
    }

    scrollTo(/*INITIAL_Y*/0);
    sendLayout();
})();
