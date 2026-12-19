cuda_tile.module @m {
  entry @adamw_fp32_5arg_tail_n777(%arg0: tile<ptr<f32>>, %arg1: tile<ptr<bf16>>, %arg2: tile<ptr<f32>>, %arg3: tile<ptr<f32>>, %arg4: tile<ptr<f32>>) {
    %0 = make_token : token
    %1, %2, %3 = get_tile_block_id : tile<i32>
    %4 = constant <i32: 256> : tile<i32>
    %5 = muli %1, %4 : tile<i32>
    %6 = reshape %5 : tile<i32> -> tile<1xi32>
    %7 = broadcast %6 : tile<1xi32> -> tile<256xi32>
    %8 = iota : tile<256xi32>
    %9 = addi %7, %8 : tile<256xi32>
    %10 = constant <i32: 777> : tile<256xi32>
    %11 = cmpi less_than %9, %10, signed : tile<256xi32> -> tile<256xi1>
    %12 = assume div_by<16>, %arg0 : tile<ptr<f32>>
    %13 = make_tensor_view %12, shape = [777], strides = [1] : tensor_view<777xf32, strides=[1]>
    %14 = make_partition_view %13 : partition_view<tile=(256), padding_value = zero, tensor_view<777xf32, strides=[1]>, dim_map=[0]>
    %15, %16, %17 = get_tile_block_id : tile<i32>
    %18, %19 = load_view_tko weak %14[%15] token=%0 : partition_view<tile=(256), padding_value = zero, tensor_view<777xf32, strides=[1]>, dim_map=[0]>, tile<i32> -> tile<256xf32>, token
    %20 = constant <f32: 0.0> : tile<256xf32>
    %21 = reshape %arg2 : tile<ptr<f32>> -> tile<1xptr<f32>>
    %22 = broadcast %21 : tile<1xptr<f32>> -> tile<256xptr<f32>>
    %23 = offset %22, %9 : tile<256xptr<f32>>, tile<256xi32> -> tile<256xptr<f32>>
    %24, %25 = load_ptr_tko weak %23, %11, %20 token=%19 : tile<256xptr<f32>>, tile<256xi1>, tile<256xf32> -> tile<256xf32>, token
    %26 = reshape %arg3 : tile<ptr<f32>> -> tile<1xptr<f32>>
    %27 = broadcast %26 : tile<1xptr<f32>> -> tile<256xptr<f32>>
    %28 = offset %27, %9 : tile<256xptr<f32>>, tile<256xi32> -> tile<256xptr<f32>>
    %29, %30 = load_ptr_tko weak %28, %11, %20 token=%25 : tile<256xptr<f32>>, tile<256xi1>, tile<256xf32> -> tile<256xf32>, token
    %31 = assume div_by<16>, %arg1 : tile<ptr<bf16>>
    %32 = make_tensor_view %31, shape = [777], strides = [1] : tensor_view<777xbf16, strides=[1]>
    %33 = make_partition_view %32 : partition_view<tile=(256), padding_value = zero, tensor_view<777xbf16, strides=[1]>, dim_map=[0]>
    %34, %35 = load_view_tko weak %33[%15] token=%0 : partition_view<tile=(256), padding_value = zero, tensor_view<777xbf16, strides=[1]>, dim_map=[0]>, tile<i32> -> tile<256xbf16>, token
    %36 = ftof %34 rounding<nearest_even> : tile<256xbf16> -> tile<256xf32>
    %37 = constant <i32: 0> : tile<i32>
    %38 = reshape %37 : tile<i32> -> tile<1xi32>
    %39 = broadcast %38 : tile<1xi32> -> tile<8xi32>
    %40 = iota : tile<8xi32>
    %41 = addi %39, %40 : tile<8xi32>
    %42 = reshape %arg4 : tile<ptr<f32>> -> tile<1xptr<f32>>
    %43 = broadcast %42 : tile<1xptr<f32>> -> tile<8xptr<f32>>
    %44 = offset %43, %41 : tile<8xptr<f32>>, tile<8xi32> -> tile<8xptr<f32>>
    %45, %46 = load_ptr_tko weak %44 token=%0 : tile<8xptr<f32>> -> tile<8xf32>, token
    %47 = constant <i32: 0> : tile<i32>
    %48 = extract %45[%47] : tile<8xf32> -> tile<1xf32>
    %49 = constant <i32: 1> : tile<i32>
    %50 = extract %45[%49] : tile<8xf32> -> tile<1xf32>
    %51 = constant <i32: 2> : tile<i32>
    %52 = extract %45[%51] : tile<8xf32> -> tile<1xf32>
    %53 = constant <i32: 3> : tile<i32>
    %54 = extract %45[%53] : tile<8xf32> -> tile<1xf32>
    %55 = constant <i32: 4> : tile<i32>
    %56 = extract %45[%55] : tile<8xf32> -> tile<1xf32>
    %57 = constant <i32: 5> : tile<i32>
    %58 = extract %45[%57] : tile<8xf32> -> tile<1xf32>
    %59 = constant <i32: 6> : tile<i32>
    %60 = extract %45[%59] : tile<8xf32> -> tile<1xf32>
    %61 = constant <i32: 7> : tile<i32>
    %62 = extract %45[%61] : tile<8xf32> -> tile<1xf32>
    %63 = broadcast %62 : tile<1xf32> -> tile<256xf32>
    %64 = mulf %36, %63 rounding<nearest_even> : tile<256xf32>
    %65 = mulf %48, %54 rounding<nearest_even> : tile<1xf32>
    %66 = constant <f32: 0.0> : tile<1xf32>
    %67 = subf %66, %65 rounding<nearest_even> : tile<1xf32>
    %68 = broadcast %67 : tile<1xf32> -> tile<256xf32>
    %69 = fma %68, %18, %18 rounding<nearest_even> : tile<256xf32>
    %70 = constant <f32: 1.0> : tile<1xf32>
    %71 = subf %70, %50 rounding<nearest_even> : tile<1xf32>
    %72 = broadcast %50 : tile<1xf32> -> tile<256xf32>
    %73 = mulf %72, %24 rounding<nearest_even> : tile<256xf32>
    %74 = broadcast %71 : tile<1xf32> -> tile<256xf32>
    %75 = fma %74, %64, %73 rounding<nearest_even> : tile<256xf32>
    %76 = subf %70, %52 rounding<nearest_even> : tile<1xf32>
    %77 = mulf %64, %64 rounding<nearest_even> : tile<256xf32>
    %78 = broadcast %52 : tile<1xf32> -> tile<256xf32>
    %79 = mulf %78, %29 rounding<nearest_even> : tile<256xf32>
    %80 = broadcast %76 : tile<1xf32> -> tile<256xf32>
    %81 = fma %80, %77, %79 rounding<nearest_even> : tile<256xf32>
    %82 = mulf %48, %58 rounding<nearest_even> : tile<1xf32>
    %83 = broadcast %60 : tile<1xf32> -> tile<256xf32>
    %84 = mulf %81, %83 rounding<nearest_even> : tile<256xf32>
    %85 = sqrt %84 rounding<nearest_even> : tile<256xf32>
    %86 = broadcast %56 : tile<1xf32> -> tile<256xf32>
    %87 = addf %85, %86 rounding<nearest_even> : tile<256xf32>
    %88 = divf %75, %87 rounding<nearest_even> : tile<256xf32>
    %89 = broadcast %82 : tile<1xf32> -> tile<256xf32>
    %90 = mulf %89, %88 rounding<nearest_even> : tile<256xf32>
    %91 = subf %69, %90 rounding<nearest_even> : tile<256xf32>
    %92 = store_view_tko weak %91, %14[%15] token=%30 : tile<256xf32>, partition_view<tile=(256), padding_value = zero, tensor_view<777xf32, strides=[1]>, dim_map=[0]>, tile<i32> -> token
    %93 = store_ptr_tko weak %23, %75, %11 token=%92 : tile<256xptr<f32>>, tile<256xf32>, tile<256xi1> -> token
    %94 = store_ptr_tko weak %28, %81, %11 token=%93 : tile<256xptr<f32>>, tile<256xf32>, tile<256xi1> -> token
    return
  }
}
