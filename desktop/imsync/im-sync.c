/*
 * im-sync.c — Minimal GTK 3 IM module for X11 remote desktop (Selkies) keycode sync.
 *
 * Queries the live X11 server keycode mapping on keypress so dynamically bound
 * Unicode characters (e.g. CJK characters injected via XTEST by macOS host IME)
 * are committed cleanly without being dropped or stale-mapped when Electron/Chrome
 * main threads are busy. Runs no background daemon and installs no IME footprint.
 */
#include <gtk/gtk.h>
#include <gtk/gtkimmodule.h>
#include <gdk/gdkx.h>
#include <X11/Xlib.h>
#include <string.h>

#define IMSYNC_ID "imsync"

typedef struct {
  GtkIMContext parent;
  GtkIMContext *delegate;
  GString *buf;
  guint idle_id;
  guint timeout_id;
  guint16 pending_kc;
} ImSyncContext;

typedef struct {
  GtkIMContextClass parent_class;
} ImSyncContextClass;

static GType imsync_type = 0;
static GObjectClass *parent_cls = NULL;

#define IMSYNC_CTX(o) ((ImSyncContext *) (o))

static KeySym
query_x11_single_keysym (GdkWindow *win, guint16 kc)
{
  GdkDisplay *disp;
  Display *xdisp;
  KeySym *syms, single = NoSymbol;
  int per = 0, i;

  if (!win)
    return NoSymbol;
  disp = gdk_window_get_display (win);
  if (!GDK_IS_X11_DISPLAY (disp))
    return NoSymbol;
  xdisp = gdk_x11_display_get_xdisplay (disp);

  gdk_x11_display_error_trap_push (disp);
  syms = XGetKeyboardMapping (xdisp, (KeyCode) kc, 1, &per);
  gdk_x11_display_error_trap_pop_ignored (disp);
  if (!syms)
    return NoSymbol;

  for (i = 0; i < per; i++)
    {
      if (syms[i] == NoSymbol)
        continue;
      if (single == NoSymbol)
        single = syms[i];
      else if (syms[i] != single)
        {
          single = NoSymbol;
          break;
        }
    }
  XFree (syms);
  return single;
}

static void
commit_buffered (ImSyncContext *self)
{
  if (self->buf->len > 0)
    {
      gchar *text = g_strdup (self->buf->str);
      g_string_truncate (self->buf, 0);
      g_signal_emit_by_name (self, "commit", text);
      g_free (text);
    }
}

static gboolean
idle_commit_cb (gpointer data)
{
  ImSyncContext *self = IMSYNC_CTX (data);
  self->idle_id = 0;
  if (self->pending_kc == 0)
    commit_buffered (self);
  return G_SOURCE_REMOVE;
}

static void
queue_idle_commit (ImSyncContext *self)
{
  if (self->idle_id == 0)
    self->idle_id = g_idle_add_full (G_PRIORITY_DEFAULT, idle_commit_cb,
                                     g_object_ref (self), g_object_unref);
}

static gboolean
timeout_commit_cb (gpointer data)
{
  ImSyncContext *self = IMSYNC_CTX (data);
  self->timeout_id = 0;
  self->pending_kc = 0;
  queue_idle_commit (self);
  return G_SOURCE_REMOVE;
}

static gboolean
imsync_filter_keypress (GtkIMContext *ctx, GdkEventKey *ev)
{
  ImSyncContext *self = IMSYNC_CTX (ctx);
  const guint mods = GDK_CONTROL_MASK | GDK_MOD1_MASK | GDK_SUPER_MASK | GDK_HYPER_MASK | GDK_META_MASK;

  if (ev->type == GDK_KEY_PRESS && (ev->state & mods) == 0)
    {
      KeySym ks = query_x11_single_keysym (ev->window, ev->hardware_keycode);
      if (ks >= 0x1000100 && ks <= 0x110ffff)
        {
          gunichar uc = (gunichar) (ks - 0x1000000);
          if (g_unichar_isprint (uc))
            {
              g_string_append_unichar (self->buf, uc);
              gtk_im_context_reset (self->delegate);
              self->pending_kc = ev->hardware_keycode;
              if (self->timeout_id == 0)
                self->timeout_id = g_timeout_add_full (G_PRIORITY_DEFAULT, 300,
                                                       timeout_commit_cb,
                                                       g_object_ref (self), g_object_unref);
              return TRUE;
            }
        }
      commit_buffered (self);
      if (ks != NoSymbol && ks != ev->keyval)
        {
          gunichar uc = gdk_keyval_to_unicode ((guint) ks);
          if (uc != 0 && g_unichar_isprint (uc))
            {
              gchar u8[8];
              u8[g_unichar_to_utf8 (uc, u8)] = '\0';
              gtk_im_context_reset (self->delegate);
              g_signal_emit_by_name (ctx, "commit", u8);
              return TRUE;
            }
        }
    }

  if (ev->type == GDK_KEY_PRESS)
    commit_buffered (self);
  else if (ev->type == GDK_KEY_RELEASE && self->buf->len > 0 && ev->hardware_keycode == self->pending_kc)
    {
      self->pending_kc = 0;
      if (self->timeout_id != 0)
        {
          g_source_remove (self->timeout_id);
          self->timeout_id = 0;
        }
      queue_idle_commit (self);
    }

  return gtk_im_context_filter_keypress (self->delegate, ev);
}

static void imsync_set_client_window (GtkIMContext *c, GdkWindow *w) { gtk_im_context_set_client_window (IMSYNC_CTX (c)->delegate, w); }
static void imsync_get_preedit (GtkIMContext *c, gchar **s, PangoAttrList **a, gint *p) { gtk_im_context_get_preedit_string (IMSYNC_CTX (c)->delegate, s, a, p); }
static void imsync_focus_in (GtkIMContext *c) { gtk_im_context_focus_in (IMSYNC_CTX (c)->delegate); }
static void imsync_focus_out (GtkIMContext *c) { if (IMSYNC_CTX (c)->pending_kc == 0) commit_buffered (IMSYNC_CTX (c)); gtk_im_context_focus_out (IMSYNC_CTX (c)->delegate); }
static void imsync_reset (GtkIMContext *c) { ImSyncContext *s = IMSYNC_CTX (c); if (s->buf->len > 0 && s->pending_kc == 0) queue_idle_commit (s); gtk_im_context_reset (s->delegate); }
static void imsync_set_cursor (GtkIMContext *c, GdkRectangle *r) { gtk_im_context_set_cursor_location (IMSYNC_CTX (c)->delegate, r); }
static void imsync_set_preedit (GtkIMContext *c, gboolean u) { gtk_im_context_set_use_preedit (IMSYNC_CTX (c)->delegate, u); }
static void imsync_set_surrounding (GtkIMContext *c, const gchar *t, gint l, gint i) { gtk_im_context_set_surrounding (IMSYNC_CTX (c)->delegate, t, l, i); }

static void fwd_commit (GtkIMContext *d, const gchar *s, GtkIMContext *self) { g_signal_emit_by_name (self, "commit", s); }
static void fwd_preedit_changed (GtkIMContext *d, GtkIMContext *self) { g_signal_emit_by_name (self, "preedit-changed"); }
static void fwd_preedit_start (GtkIMContext *d, GtkIMContext *self) { g_signal_emit_by_name (self, "preedit-start"); }
static void fwd_preedit_end (GtkIMContext *d, GtkIMContext *self) { g_signal_emit_by_name (self, "preedit-end"); }
static gboolean fwd_retrieve (GtkIMContext *d, GtkIMContext *self) { gboolean h = FALSE; g_signal_emit_by_name (self, "retrieve-surrounding", &h); return h; }
static gboolean fwd_delete (GtkIMContext *d, gint o, gint n, GtkIMContext *self) { gboolean h = FALSE; g_signal_emit_by_name (self, "delete-surrounding", o, n, &h); return h; }

static void
imsync_init (ImSyncContext *self)
{
  self->buf = g_string_new (NULL);
  self->idle_id = 0;
  self->timeout_id = 0;
  self->pending_kc = 0;
  self->delegate = gtk_im_context_simple_new ();
  g_signal_connect (self->delegate, "commit", G_CALLBACK (fwd_commit), self);
  g_signal_connect (self->delegate, "preedit-changed", G_CALLBACK (fwd_preedit_changed), self);
  g_signal_connect (self->delegate, "preedit-start", G_CALLBACK (fwd_preedit_start), self);
  g_signal_connect (self->delegate, "preedit-end", G_CALLBACK (fwd_preedit_end), self);
  g_signal_connect (self->delegate, "retrieve-surrounding", G_CALLBACK (fwd_retrieve), self);
  g_signal_connect (self->delegate, "delete-surrounding", G_CALLBACK (fwd_delete), self);
}

static void
imsync_finalize (GObject *obj)
{
  ImSyncContext *self = IMSYNC_CTX (obj);
  g_signal_handlers_disconnect_by_data (self->delegate, self);
  g_object_unref (self->delegate);
  g_string_free (self->buf, TRUE);
  parent_cls->finalize (obj);
}

static void
imsync_class_init (ImSyncContextClass *klass)
{
  GtkIMContextClass *im = GTK_IM_CONTEXT_CLASS (klass);
  GObjectClass *go = G_OBJECT_CLASS (klass);
  parent_cls = g_type_class_peek_parent (klass);
  go->finalize = imsync_finalize;
  im->filter_keypress = imsync_filter_keypress;
  im->set_client_window = imsync_set_client_window;
  im->get_preedit_string = imsync_get_preedit;
  im->focus_in = imsync_focus_in;
  im->focus_out = imsync_focus_out;
  im->reset = imsync_reset;
  im->set_cursor_location = imsync_set_cursor;
  im->set_use_preedit = imsync_set_preedit;
  im->set_surrounding = imsync_set_surrounding;
}

static const GtkIMContextInfo imsync_info = {
  IMSYNC_ID, "X11 Keycode Sync", "", "", ""
};
static const GtkIMContextInfo *info_list[] = { &imsync_info };

G_MODULE_EXPORT void
im_module_init (GTypeModule *mod)
{
  const GTypeInfo ti = {
    sizeof (ImSyncContextClass), NULL, NULL,
    (GClassInitFunc) imsync_class_init, NULL, NULL,
    sizeof (ImSyncContext), 0, (GInstanceInitFunc) imsync_init, NULL
  };
  imsync_type = g_type_module_register_type (mod, GTK_TYPE_IM_CONTEXT, "ImSyncContext", &ti, 0);
}

G_MODULE_EXPORT void im_module_exit (void) {}
G_MODULE_EXPORT void im_module_list (const GtkIMContextInfo ***l, int *n) { *l = info_list; *n = G_N_ELEMENTS (info_list); }
G_MODULE_EXPORT GtkIMContext *im_module_create (const gchar *id) { return strcmp (id, IMSYNC_ID) == 0 ? GTK_IM_CONTEXT (g_object_new (imsync_type, NULL)) : NULL; }
