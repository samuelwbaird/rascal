// wrap an element or selection of elements with convenient accessors
class Selection {
	constructor (rootOrSelector, selector = null) {
		if (rootOrSelector instanceof Node) {
			this.root = rootOrSelector;
		} else {
			this.root = document.body;
			selector = rootOrSelector
		}
		
		if (selector === null) {
			this.query = () => [this.root];
		} else {
			this.query = () => this.root.querySelectorAll(selector);
		}
	}
	
	apply (fn) {
		for (const n of this.query()) {
			fn(n);
		}
		return this;
	}
	
	show (visible = true) {
		return this.apply((n) => {
			n.style.display = (visible ? '': 'none');
		});
	}
	
	style (styleProps) {
		return this.apply((n) => {
			for (const [name, v] of Object.entries(styleProps)) {
				n.style[name] = v;
			}
		});
	}
	
	text (innerText) {
		return this.apply((n) => {
			n.innerText = innerText;
		});
	}
	
	html (innerHTML) {
		return this.apply((n) => {
			n.innerHTML = innerHTML;
		});
	}
	
	setClass(className, active) {
		return this.apply((n) => {
			if (active && !n.classList.contains(className)) {
				n.classList.add(className);
			} else if (!active && n.classList.contains(className)) {
				n.classList.remove(className);
			}
		});
	}
}

// wrap a selector, or element and selector with a convenient wrapper
export function $(rootOrSelector, selector = null) {
	return new Selection(rootOrSelector, selector);
}

// open a websocket (with automatic reconnect, and assuming JSON messages)
export function connectSocket(url, params = null, handler = null) {
	handler = handler ?? {};
	
	const protocol = location.protocol === 'https:' ? 'wss:' : 'ws:';
	let socket = new WebSocket(protocol + '//' + location.host + url + '?' + (new URLSearchParams(params ?? {})).toString());
	socket.onmessage = (message) => {
		if (handler.onmessage && !handler.closed) {
			handler.onmessage(JSON.parse(message.data));
		}
	}
	socket.onclose = () => {
		setTimeout(connectSocket, 1000, url, params, handler);
	}
	
	handler.send = (message) => {
		if (socket && socket.readyState === WebSocket.OPEN) {
			socket.send(JSON.stringify(message));
		}
	}
	handler.close = () => {
		if (socket) {
			socket.onclose = null;
			socket.close();
			socket = null;
		}
	}
	
	return handler;
}