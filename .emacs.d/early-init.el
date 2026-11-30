;;; early-init.el --- Configure frames before they are created -*- lexical-binding: t; -*-

;; Keep the native toolbar from appearing while the regular init file loads.
(setq tool-bar-mode nil)
(add-to-list 'initial-frame-alist '(tool-bar-lines . 0))
(add-to-list 'default-frame-alist '(tool-bar-lines . 0))

;;; early-init.el ends here
