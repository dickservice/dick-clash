package android.content

import java.io.File

class Intent(val action: String? = null)

class Context(val filesDir: File) {
    fun getString(id: Int): String = when (id) {
        com.follow.clash.common.R.string.app_name -> "Dick Service"
        else -> error("Unknown string resource: $id")
    }
}
