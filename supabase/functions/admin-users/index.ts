import { serve } from "https://deno.land/std@0.168.0/http/server.ts"
import { createClient } from "https://esm.sh/@supabase/supabase-js@2"

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
}

const ADMIN_EMAIL = "adriansodre1@gmail.com"

serve(async (req) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders })
  }

  try {
    const authHeader = req.headers.get("Authorization")
    if (!authHeader) {
      return new Response(JSON.stringify({ error: "Não autorizado" }), {
        status: 401, headers: { ...corsHeaders, "Content-Type": "application/json" }
      })
    }

    const supabaseUrl = Deno.env.get("SUPABASE_URL")!
    const serviceKey  = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!
    const anonKey     = Deno.env.get("SUPABASE_ANON_KEY")!

    // Verificar se o usuário é admin
    const userClient = createClient(supabaseUrl, anonKey, {
      global: { headers: { Authorization: authHeader } }
    })
    const { data: { user }, error: userError } = await userClient.auth.getUser()
    if (userError || !user || user.email !== ADMIN_EMAIL) {
      return new Response(JSON.stringify({ error: "Acesso negado" }), {
        status: 403, headers: { ...corsHeaders, "Content-Type": "application/json" }
      })
    }

    const adminClient = createClient(supabaseUrl, serviceKey)
    const { action, userId, email } = await req.json()

    // ── LIST USERS ──────────────────────────────────────────
    if (action === "list") {
      const { data, error } = await adminClient.auth.admin.listUsers()
      if (error) throw error
      return new Response(JSON.stringify({ users: data.users }), {
        headers: { ...corsHeaders, "Content-Type": "application/json" }
      })
    }

    // ── DB STATS ────────────────────────────────────────────
    if (action === "db-stats") {
      // Tamanho de cada tabela do app
      const tables = ["categories", "transactions", "fixed_expenses", "fixed_skipped", "installments", "investments"]
      const tableStats = []
      let totalBytes = 0

      for (const table of tables) {
        const { data, error } = await adminClient.rpc("table_size", { table_name: table })
        if (!error && data) {
          tableStats.push({ table, bytes: data })
          totalBytes += data as number
        }
      }

      // Contar registros por tabela
      const counts: Record<string, number> = {}
      for (const table of tables) {
        const { count } = await adminClient.from(table).select("*", { count: "exact", head: true })
        counts[table] = count ?? 0
      }

      const { count: activeFixedCount, error: activeFixedError } = await adminClient
      .from("fixed_expenses").select("*", { count: "exact", head: true }).eq("active", true)
    if (activeFixedError) throw activeFixedError
    counts.active_fixed_expenses = activeFixedCount ?? 0

    // Plano free do Supabase: 500MB = 524288000 bytes
      const LIMIT_BYTES = 500 * 1024 * 1024

      return new Response(JSON.stringify({
        total_bytes: totalBytes,
        limit_bytes: LIMIT_BYTES,
        percent_used: ((totalBytes / LIMIT_BYTES) * 100).toFixed(2),
        tables: tableStats,
        counts,
      }), { headers: { ...corsHeaders, "Content-Type": "application/json" } })
    }

    // ── RESET PASSWORD ──────────────────────────────────────
    if (action === "reset-password") {
      if (typeof email !== "string" || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email.trim())) {
        return new Response(JSON.stringify({ error: "E-mail inválido" }), {
          status: 400, headers: { ...corsHeaders, "Content-Type": "application/json" }
        })
      }
      // Do not use generateLink: it generates a link without delivering email.
      const { error } = await userClient.auth.resetPasswordForEmail(email.trim(), {
        redirectTo: "https://adriansodr3.github.io/financas-flutter/",
      })
      if (error) throw error
      return new Response(JSON.stringify({ success: true }), {
        headers: { ...corsHeaders, "Content-Type": "application/json" }
      })
    }

    // ── RESET CHAT PASSWORD ─────────────────────────────────
    // As conversas são cifradas de ponta a ponta: aqui só se pede uma senha nova.
    // Ninguém, nem o administrador, passa a ler as mensagens.
    if (action === "reset-chat-password") {
      const fail = (error: string, status: number) => new Response(JSON.stringify({ error }), {
        status, headers: { ...corsHeaders, "Content-Type": "application/json" }
      })
      const { data: target, error: targetError } = await adminClient.auth.admin.getUserById(String(userId ?? ""))
      if (targetError || !target?.user?.email) return fail("Usuário não encontrado", 404)
      const { count, error: keyError } = await adminClient
        .from("chat_keys").select("id", { count: "exact", head: true }).eq("user_id", target.user.id)
      if (keyError) throw keyError
      if (!count) return fail("Esta pessoa ainda não criou a senha das conversas", 409)

      const { error: markError } = await adminClient.auth.admin.updateUserById(target.user.id, {
        app_metadata: { chat_reset_at: new Date().toISOString() },
      })
      if (markError) throw markError
      const { error: mailError } = await userClient.auth.signInWithOtp({
        email: target.user.email,
        options: {
          shouldCreateUser: false,
          emailRedirectTo: "https://adriansodr3.github.io/financas-flutter/?open=amigos",
        },
      })
      if (mailError) {
        console.error("Chat reset email not sent", mailError.status, mailError.code)
        return fail("A troca foi pedida e aparece no app, mas o e-mail não saiu. Tente de novo em um minuto", 502)
      }
      return new Response(JSON.stringify({ success: true }), {
        headers: { ...corsHeaders, "Content-Type": "application/json" }
      })
    }

    // ── DELETE USER ─────────────────────────────────────────
    if (action === "delete") {
      // 1. Revogar TODAS as sessões ativas do usuário em todos os dispositivos
      await adminClient.auth.admin.signOut(userId, 'global')
      // 2. Deletar o usuário (invalida permanentemente todos os tokens)
      const { error } = await adminClient.auth.admin.deleteUser(userId)
      if (error) throw error
      return new Response(JSON.stringify({ success: true }), {
        headers: { ...corsHeaders, "Content-Type": "application/json" }
      })
    }

    // ── INVITE USER ─────────────────────────────────────────
    if (action === "invite") {
      try {
        const { data, error } = await adminClient.auth.admin.inviteUserByEmail(email, {
          redirectTo: "https://adriansodr3.github.io/financas-flutter/"
        })
        if (error) {
          return new Response(JSON.stringify({ error: error.message || JSON.stringify(error) }), {
            status: 400, headers: { ...corsHeaders, "Content-Type": "application/json" }
          })
        }
        return new Response(JSON.stringify({ success: true, user: data?.user?.email }), {
          headers: { ...corsHeaders, "Content-Type": "application/json" }
        })
      } catch (inviteErr) {
        return new Response(JSON.stringify({ error: String(inviteErr) }), {
          status: 500, headers: { ...corsHeaders, "Content-Type": "application/json" }
        })
      }
    }

    // ── PENDING USERS ────────────────────────────────────────
    if (action === "pending-users") {
      const { data, error } = await adminClient
        .from('user_profiles')
        .select('*')
        .eq('status', 'pending')
        .order('created_at', { ascending: false })
      if (error) throw error
      return new Response(JSON.stringify({ users: data }), {
        headers: { ...corsHeaders, "Content-Type": "application/json" }
      })
    }

    // ── APPROVE USER ─────────────────────────────────────────
    if (action === "approve") {
      const { data, error } = await adminClient
        .from('user_profiles')
        .update({ status: 'approved', approved_at: new Date().toISOString() })
        .eq('id', userId)
        .eq('status', 'pending')
        .select('id')
        .maybeSingle()
      if (error) throw error
      if (!data) {
        return new Response(JSON.stringify({ error: "Cadastro pendente não encontrado" }), {
          status: 404, headers: { ...corsHeaders, "Content-Type": "application/json" }
        })
      }
      return new Response(JSON.stringify({ success: true }), {
        headers: { ...corsHeaders, "Content-Type": "application/json" }
      })
    }

    // ── REJECT USER ──────────────────────────────────────────
    if (action === "reject") {
      // Rejeitar: deletar o usuário completamente
      await adminClient.auth.admin.signOut(userId, 'global')
      const { error } = await adminClient.auth.admin.deleteUser(userId)
      if (error) throw error
      return new Response(JSON.stringify({ success: true }), {
        headers: { ...corsHeaders, "Content-Type": "application/json" }
      })
    }

    return new Response(JSON.stringify({ error: "Ação inválida" }), {
      status: 400, headers: { ...corsHeaders, "Content-Type": "application/json" }
    })

  } catch (error) {
    return new Response(JSON.stringify({ error: error.message }), {
      status: 500, headers: { ...corsHeaders, "Content-Type": "application/json" }
    })
  }
})
