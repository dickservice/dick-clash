package android.database

interface Cursor : AutoCloseable {
    val columnNames: Array<String>
    val count: Int
    fun moveToFirst(): Boolean
    fun moveToNext(): Boolean
    fun getColumnIndexOrThrow(name: String): Int
    fun getString(column: Int): String?
    fun getInt(column: Int): Int
    override fun close() {}
}

class MatrixCursor(override val columnNames: Array<String>) : Cursor {
    private val rows = mutableListOf<Array<Any?>>()
    private var position = -1
    override val count: Int get() = rows.size

    fun newRow(): RowBuilder {
        val row = arrayOfNulls<Any>(columnNames.size)
        rows.add(row)
        return RowBuilder(row)
    }

    inner class RowBuilder(private val row: Array<Any?>) {
        fun add(name: String, value: Any?): RowBuilder = apply {
            columnNames.forEachIndexed { index, column ->
                if (column == name) row[index] = value
            }
        }
    }

    override fun moveToFirst(): Boolean {
        position = 0
        return rows.isNotEmpty()
    }

    override fun moveToNext(): Boolean {
        position++
        return position < rows.size
    }

    override fun getColumnIndexOrThrow(name: String): Int =
        columnNames.indexOf(name).also { require(it >= 0) { "Unknown column: $name" } }

    override fun getString(column: Int): String? = rows[position][column]?.toString()
    override fun getInt(column: Int): Int = (rows[position][column] as Number).toInt()
}
