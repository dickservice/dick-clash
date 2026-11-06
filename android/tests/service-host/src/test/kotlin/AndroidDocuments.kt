package android.provider

import android.content.Context
import android.database.Cursor
import android.os.CancellationSignal
import android.os.ParcelFileDescriptor

object DocumentsContract {
    object Root {
        const val COLUMN_ROOT_ID = "root_id"
        const val COLUMN_FLAGS = "flags"
        const val COLUMN_ICON = "icon"
        const val COLUMN_TITLE = "title"
        const val COLUMN_SUMMARY = "summary"
        const val COLUMN_DOCUMENT_ID = "document_id"
        const val FLAG_LOCAL_ONLY = 2
    }

    object Document {
        const val COLUMN_DOCUMENT_ID = "document_id"
        const val COLUMN_DISPLAY_NAME = "_display_name"
        const val COLUMN_MIME_TYPE = "mime_type"
        const val COLUMN_FLAGS = "flags"
        const val COLUMN_SIZE = "_size"
        const val MIME_TYPE_DIR = "vnd.android.document/directory"
        const val FLAG_SUPPORTS_WRITE = 2
        const val FLAG_SUPPORTS_DELETE = 4
    }
}

abstract class DocumentsProvider {
    var context: Context? = null
    abstract fun onCreate(): Boolean
    abstract fun queryRoots(projection: Array<String>?): Cursor
    abstract fun queryChildDocuments(
        parentDocumentId: String,
        projection: Array<String>?,
        sortOrder: String?,
    ): Cursor
    abstract fun queryDocument(documentId: String, projection: Array<String>?): Cursor
    abstract fun openDocument(
        documentId: String,
        mode: String,
        signal: CancellationSignal?,
    ): ParcelFileDescriptor
}
